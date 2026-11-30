import Darwin
import Foundation
import Synchronization
@testable import TerminalSession

/// A real Unix listener. A test can withhold an RPC response, drop the connection, or drive
/// a credit-limited output stream while the other channels keep moving.
final class HCMockServer: Sendable {
  struct Options {
    var helloResize = true
    var helloGate: MockGate?
    var observerResize = true
    var holdObserver = false
    var missing = false
    var finished = false
    var unavailable = false
    var holdMethod: String?
    var reuseChannel: UInt32?
    var terminalSnapshots: [JSONValue] = []
  }

  struct State {
    var options = Options()
    var sockets = [MockSocket]()
    var accepted = 0
    var nextChannel: UInt32 = 0
    var frames = [HCFrame]()
    var methods = [String]()
    var attachTargets = [String]()
    var held: (@Sendable () -> Void)?
    var stopped = false
  }

  let state: Mutex<State>
  let path: String
  private let listener: Int32
  static let reset = "\u{18}\u{1b}[!p\u{1b}[?2004l\u{1b}[?1l\u{1b}[?1000l\u{1b}[?1049l\u{1b}[H\u{1b}[2J"

  init(path: String? = nil, options: Options = Options()) throws {
    self.path = path ?? FileManager.default.currentDirectoryPath + "/.build/h" + UUID().uuidString.prefix(6)
    state = Mutex(State(options: options))
    listener = socket(AF_UNIX, SOCK_STREAM, 0)
    guard listener >= 0 else { throw POSIXError(.EMFILE) }
    var address = sockaddr_un()
    address.sun_family = sa_family_t(AF_UNIX)
    let bytes = Array(self.path.utf8) + [0]
    guard bytes.count <= MemoryLayout.size(ofValue: address.sun_path) else {
      Darwin.close(listener)
      throw POSIXError(.ENAMETOOLONG)
    }
    withUnsafeMutableBytes(of: &address.sun_path) { $0.copyBytes(from: bytes) }
    let fd = listener
    let bound = withUnsafePointer(to: &address) {
      $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { bind(fd, $0, socklen_t(MemoryLayout<sockaddr_un>.size)) }
    }
    guard bound == 0, listen(fd, 8) == 0 else {
      Darwin.close(fd)
      throw POSIXError(.EADDRINUSE)
    }
    Thread { [self] in acceptClients() }.start()
  }

  private func acceptClients() {
    while true {
      let fd = accept(listener, nil, nil)
      guard fd >= 0 else { return }
      var yes: Int32 = 1
      setsockopt(fd, SOL_SOCKET, SO_NOSIGPIPE, &yes, socklen_t(MemoryLayout<Int32>.size))
      let socket = MockSocket(fd: fd)
      let stopped = state.withLock {
        if !$0.stopped {
          $0.sockets.append(socket)
          $0.accepted += 1
        }
        return $0.stopped
      }
      if stopped { socket.finish()
        return
      }
      Thread { [self] in
        defer {
          socket.finish()
          state.withLock { $0.sockets.removeAll { $0 === socket } }
        }
        try? serve(socket)
      }.start()
    }
  }

  func stop() {
    let sockets = state.withLock {
      $0.stopped = true
      $0.held = nil
      return $0.sockets
    }
    Darwin.shutdown(listener, SHUT_RDWR)
    Darwin.close(listener)
    unlink(path)
    sockets.forEach { $0.drop() }
  }

  private func serve(_ socket: MockSocket) throws {
    var buffer = Data()
    while !buffer.contains(10) {
      guard let bytes = socket.read() else { return }
      buffer.append(bytes)
    }
    let hello = try JSONValue.parse(buffer)
    guard hello["method"]?.string == "hello", hello["params"]?["framed"]?.bool == true else { return }
    state.withLock { $0.options.helloGate }?.wait()
    var features = ["attach", "events"]
    if state.withLock({ $0.options.helloResize }) { features.append("resize_notifications") }
    let result: JSONValue = .object(["generation": .int(1), "features": .array(features.map(JSONValue.string)),
                                     "framed": .bool(true)])
    let response = try Self.reply(id: hello["id"], result: result).serialized()
    socket.write(response.prefix(3))
    socket.write(response.dropFirst(3) + Data([10]))
    buffer = Data()
    while let bytes = socket.read() {
      buffer.append(bytes)
      while let frame = try HCFrame.next(in: &buffer) {
        if frame.channel == 0 {
          try rpc(JSONValue.parse(frame.payload), socket: socket)
        } else {
          state.withLock { $0.frames.append(frame) }
        }
      }
    }
  }

  private static func reply(id: JSONValue?, result: JSONValue) -> JSONValue {
    .object(["jsonrpc": .string("2.0"), "id": id ?? .null, "result": result])
  }

  private func rpc(_ json: JSONValue, socket: MockSocket) throws {
    let method = json["method"]?.string ?? ""
    let (channel, options) = state.withLock {
      $0.methods.append(method)
      if method == "terminal.attach", let terminal = json["params"]?["terminal"]?.string {
        $0.attachTargets.append(terminal)
      }
      $0.nextChannel += 1
      let channel = $0.options.reuseChannel ?? $0.nextChannel
      $0.options.reuseChannel = nil
      return (channel, $0.options)
    }
    let observer = json["params"]?["observe"]?.bool == true
    var result: [String: JSONValue] = [
      "channel": .int(Int(channel)),
      "resize_notifications": .bool(options.observerResize)
    ]
    if method == "events.subscribe" { result["terminals"] = .array(options.terminalSnapshots) }
    var reply = Self.reply(id: json["id"], result: .object(result))
    let kind: String? = if options.missing {
      "not_found"
    } else if method == "terminal.attach", options.finished {
      "finished"
    } else if method == "terminal.attach", options.unavailable {
      "unavailable"
    } else {
      nil
    }
    if let kind {
      reply = .object(["id": json["id"] ?? .null, "jsonrpc": .string("2.0"), "error": .object([
        "code": .int(-32000), "message": .string("gone"),
        "data": .object(["kind": .string(kind)])
      ])])
    }
    var batch = try HCFrame(channel: 0, kind: .data, payload: reply.serialized()).encoded()
    if kind == nil, method == "terminal.attach" {
      if observer {
        batch += HCFrame(channel: channel, kind: .resize, payload: Data([40, 0, 8, 0])).encoded()
      }
      let paint = observer ? Self.reset + "observer-\(channel)\u{1b}[?1h\u{1b}[?2004h" : "INPUT-COPY"
      batch += HCFrame(channel: channel, kind: .data, payload: Data(paint.utf8)).encoded()
    }
    if (observer && options.holdObserver) || options.holdMethod == method {
      let delayed = batch
      state.withLock { $0.held = { socket.write(delayed) } }
    } else {
      socket.write(batch)
    }
  }

  func emit(_ kind: HCFrame.Kind, on channel: UInt32, _ bytes: Data) {
    state.withLock { $0.sockets.last }?.write(HCFrame(channel: channel, kind: kind, payload: bytes).encoded())
  }

  func received(_ kind: HCFrame.Kind, on channel: UInt32) -> [Data] {
    state.withLock { $0.frames.filter { $0.kind == kind && $0.channel == channel }.map(\.payload) }
  }

  func credited(_ channel: UInt32) -> Int {
    received(.credit, on: channel).reduce(0) { $0 + Int(HCFrame.integer($1, at: 0) as UInt32) }
  }
}
