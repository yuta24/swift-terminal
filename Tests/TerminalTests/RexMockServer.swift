import Darwin
import Foundation
import GhosttyVt
import Synchronization
@testable import TerminalSession

/// A small Rex server for tests: the control and data WebSockets on a Unix socket, one thread per
/// connection. Control requests get a plain answer unless the test's `policy` holds them; a held
/// request is answered later with `MockRequest.answer`. Each data connection runs the test's `data`
/// script, which may hold the upgrade, send a WELCOME and a snapshot, and close or drop the
/// connection. `log` keeps what happened, in order.
final class RexMockServer: Sendable {
  enum Answer {
    case ok(JSONValue)
    case error(String)
  }

  enum Decision {
    /// The plain answer (`defaultAnswer`).
    case answer
    /// Kept in `requests`, unanswered, for the test to answer.
    case hold
    case reply(Answer)
  }

  private struct State {
    var policy: @Sendable (MockRequest) -> Decision = { _ in .answer }
    var data: @Sendable (MockDataConnection) -> Void = { $0.serve() }
    var requests = [MockRequest]()
    var log = [String]()
    var controlConnections = 0
    var dataConnections = 0
    var sockets = [MockSocket]()
    var stopped = false
  }

  static let view = """
  {"revision":1,"session_id":"session:a","label":"work","active_window_id":"window:1",
   "windows":[{"window_id":"window:1","label":"one","focused_block_id":"block:x","layers":[
     {"layer_id":"layer:1","kind":"tiled","bounds":[0,0,1,1],"layout":null,"blocks":[
       {"block_id":"block:x","creator_name":"com.superlogical.terminal","label":"x"}]}]}]}
  """

  let path: String
  let snapshot: Data
  private let listener: Int32
  private let state = Mutex(State())

  init() throws {
    path = NSTemporaryDirectory() + "rexmock-\(UUID().uuidString.prefix(8)).sock"
    snapshot = try Self.encodeSnapshot("mock screen")
    listener = socket(AF_UNIX, SOCK_STREAM, 0)
    guard listener >= 0 else { throw RexError.connectionClosed("mock socket") }
    var address = sockaddr_un()
    address.sun_family = sa_family_t(AF_UNIX)
    let bytes = Array(path.utf8)
    guard bytes.count < MemoryLayout.size(ofValue: address.sun_path) else { throw RexError.notFound("short path") }
    withUnsafeMutableBytes(of: &address.sun_path) { raw in
      raw.copyBytes(from: bytes)
      raw[bytes.count] = 0
    }
    let bound = withUnsafePointer(to: &address) {
      $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
        bind(listener, $0, socklen_t(MemoryLayout<sockaddr_un>.size))
      }
    }
    guard bound == 0, listen(listener, 16) == 0 else { throw RexError.connectionClosed("mock bind") }
    let listener = listener
    Thread { [self] in
      while true {
        let client = accept(listener, nil, nil)
        guard client >= 0 else { return }
        var one: Int32 = 1
        setsockopt(client, SOL_SOCKET, SO_NOSIGPIPE, &one, socklen_t(MemoryLayout<Int32>.size))
        let socket = MockSocket(fd: client)
        let stopped = state.withLock { state -> Bool in
          if !state.stopped { state.sockets.append(socket) }
          return state.stopped
        }
        if stopped {
          socket.finish()
          continue
        }
        Thread { [self] in serve(socket) }.start()
      }
    }.start()
  }

  /// Closes every connection and the listener.
  func stop() {
    let sockets = state.withLock { state -> [MockSocket] in
      state.stopped = true
      return state.sockets
    }
    Darwin.shutdown(listener, SHUT_RDWR)
    Darwin.close(listener)
    unlink(path)
    for socket in sockets {
      socket.drop()
    }
  }

  // MARK: - What the test sets and reads

  func setPolicy(_ policy: @escaping @Sendable (MockRequest) -> Decision) {
    state.withLock { $0.policy = policy }
  }

  func setData(_ script: @escaping @Sendable (MockDataConnection) -> Void) {
    state.withLock { $0.data = script }
  }

  var log: [String] {
    state.withLock { $0.log }
  }

  var requests: [MockRequest] {
    state.withLock { $0.requests }
  }

  func requests(_ method: String) -> [MockRequest] {
    requests.filter { $0.method == method }
  }

  var dataConnections: Int {
    state.withLock { $0.dataConnections }
  }

  func record(_ entry: String) {
    state.withLock { $0.log.append(entry) }
  }

  func logged(_ entry: String) -> Bool {
    log.contains(entry)
  }

  // MARK: - Connections

  private func serve(_ socket: MockSocket) {
    defer {
      socket.finish()
      // Its descriptor number may be reused now: `stop()` must not shut that one down.
      state.withLock { $0.sockets.removeAll { $0 === socket } }
    }
    var reader = FrameReader()
    guard let head = reader.readHead(socket) else { return }
    let lines = head.components(separatedBy: "\r\n")
    let path = lines.first?.split(separator: " ").dropFirst().first.map(String.init) ?? ""
    var headers = [String: String]()
    for line in lines.dropFirst() {
      guard let colon = line.firstIndex(of: ":") else { continue }
      headers[line[..<colon].lowercased()] = line[line.index(after: colon)...].trimmingCharacters(in: .whitespaces)
    }
    let upgrade = Self.upgradeResponse(key: headers["sec-websocket-key"] ?? "",
                                       subprotocol: headers["sec-websocket-protocol"] ?? "")
    if path == "/api/control" {
      let index = state.withLock { state -> Int in
        state.controlConnections += 1
        return state.controlConnections
      }
      socket.write(upgrade)
      control(socket, reader: &reader, index: index)
      record("control \(index) closed")
    } else {
      let (index, script) = state.withLock { state -> (Int, @Sendable (MockDataConnection) -> Void) in
        state.dataConnections += 1
        return (state.dataConnections, state.data)
      }
      record("data \(index) requested")
      script(MockDataConnection(index: index, socket: socket, reader: reader, upgrade: upgrade, server: self))
    }
  }

  private func control(_ socket: MockSocket, reader: inout FrameReader, index: Int) {
    guard let hello = reader.next(socket), hello.opcode == WebSocketOpcode.text.rawValue,
          let json = try? JSONValue.parse(hello.payload) else { return }
    let resumed = json["reconnect_token"] != nil
    socket.sendText(.object([
      "type": .string("welcome"),
      "protocol": .string(RexAPI.controlSubprotocol),
      "api_revision": .int(RexAPI.revision),
      "client": .object([
        "id": .string("client:\(index)"),
        "resumed": .bool(resumed),
        "reconnect_token": .string("token")
      ])
    ]))
    while let frame = reader.next(socket) {
      if frame.opcode == WebSocketOpcode.close.rawValue { return }
      guard frame.opcode == WebSocketOpcode.text.rawValue, let json = try? JSONValue.parse(frame.payload),
            let id = json["id"]?.string, let method = json["method"]?.string else { continue }
      let request = MockRequest(method: method, payload: json["payload"] ?? .null, connection: index, id: id,
                                socket: socket, server: self)
      let policy = state.withLock { state in
        state.requests.append(request)
        state.log.append("request \(request.label)")
        return state.policy
      }
      switch policy(request) {
      case .answer: request.answer(.ok(Self.defaultAnswer(method, connection: index)))
      case .hold: break
      case let .reply(answer): request.answer(answer)
      }
    }
  }
}

extension RexMockServer {
  static func defaultAnswer(_ method: String, connection: Int) -> JSONValue {
    let view = (try? JSONValue.parse(Data(view.utf8))) ?? .null
    switch method {
    case "session.attach": return .object(["view": view])
    case "session.view": return view
    // 16 zero bytes, base64url without padding.
    case "data.connect": return .object(["ticket": .string(String(repeating: "A", count: 22))])
    case "session.own_block":
      return .object(["blocks": .array([.object(["block_id": .string("block:x"),
                                                 "owner": .string("client:\(connection)")])])])
    default: return .object([:])
    }
  }

  fileprivate static func upgradeResponse(key: String, subprotocol: String) -> Data {
    Data((
      "HTTP/1.1 101 Switching Protocols\r\nUpgrade: websocket\r\nConnection: Upgrade\r\n"
        + "Sec-WebSocket-Accept: \(WebSocketHandshake.acceptValue(for: key))\r\n"
        + "Sec-WebSocket-Protocol: \(subprotocol)\r\n\r\n"
    ).utf8)
  }

  fileprivate static func encodeSnapshot(_ text: String) throws -> Data {
    let screen = try VTScreen(columns: 20, rows: 3)
    screen.feed(Data(text.utf8))
    var pointer: UnsafeMutablePointer<UInt8>?
    var length = 0
    guard ghostty_snapshot_encode_alloc(screen.terminal, nil, &pointer, &length) == GHOSTTY_SUCCESS,
          let pointer else { throw RexError.snapshot("mock encode") }
    defer { ghostty_free(nil, pointer, length) }
    return Data(bytes: pointer, count: length)
  }
}

/// A control request the mock received.
final class MockRequest: Sendable {
  let method: String
  let payload: JSONValue
  let connection: Int
  private let id: String
  private let socket: MockSocket
  private let server: RexMockServer

  init(method: String, payload: JSONValue, connection: Int, id: String, socket: MockSocket,
       server: RexMockServer) {
    self.method = method
    self.payload = payload
    self.connection = connection
    self.id = id
    self.socket = socket
    self.server = server
  }

  /// The `data` argument of a terminal write.
  var writeData: String? {
    payload["args"]?["data"]?.string
  }

  func answer(_ answer: RexMockServer.Answer) {
    var response: [String: JSONValue] = ["type": .string("response"), "id": .string(id)]
    switch answer {
    case let .ok(payload):
      response["payload"] = payload
    case let .error(code):
      response["error"] = .object(["code": .string(code), "status": .int(404), "message": .string("mock")])
    }
    server.record("reply \(label)")
    socket.sendText(.object(response))
  }

  /// Breaks the control protocol on this request's connection: a binary message, which the
  /// client refuses (`RexError.protocolViolation`) and closes the connection for.
  func violateProtocol() {
    server.record("violation \(connection)")
    socket.sendFrame(opcode: WebSocketOpcode.binary.rawValue, Data([0]))
  }

  /// `method`, plus the written data for a terminal write.
  var label: String {
    writeData.map { "\(method) \($0)" } ?? method
  }
}

/// One data connection, driven by a test script on its own thread.
final class MockDataConnection: Sendable {
  enum Handshake: Equatable {
    case hello
    case resume
  }

  let index: Int
  private let socket: MockSocket
  private let reader: Mutex<FrameReader>
  private let upgradeResponse: Data
  private let server: RexMockServer

  fileprivate init(index: Int, socket: MockSocket, reader: FrameReader, upgrade: Data, server: RexMockServer) {
    self.index = index
    self.socket = socket
    self.reader = Mutex(reader)
    upgradeResponse = upgrade
    self.server = server
  }

  /// The plain stream: upgrade, HELLO or RESUME, WELCOME, the whole snapshot (not after a
  /// RESUME), then wait for the client to close.
  func serve(snapshot: Bool = true) {
    upgrade()
    guard let handshake = readHandshake() else { return }
    welcome()
    if snapshot, handshake == .hello { sendSnapshot() }
    waitUntilClosed()
  }

  /// The snapshot, or only its first `prefix` bytes (the decoder then waits for the rest).
  func sendSnapshot(prefix: Int? = nil) {
    send(prefix.map { server.snapshot.prefix($0) } ?? server.snapshot)
    record(prefix == nil ? "snapshot sent" : "partial snapshot sent")
  }

  func upgrade() {
    socket.write(upgradeResponse)
  }

  /// HELLO or RESUME; nil when the client closed first.
  func readHandshake() -> Handshake? {
    guard let frame = reader.withLock({ $0.next(socket) }), frame.opcode == WebSocketOpcode.binary.rawValue,
          let kind = frame.payload.first else {
      record("closed before a handshake")
      return nil
    }
    let handshake: Handshake = kind == 2 ? .resume : .hello
    record(handshake == .resume ? "resume" : "hello")
    return handshake
  }

  func welcome(nonce: UInt64 = 7) {
    var data = Data([0x81])
    data.append(Data(repeating: UInt8(index), count: 16))
    data.append(Data(count: 3))
    withUnsafeBytes(of: UInt32(60000).littleEndian) { data.append(contentsOf: $0) }
    withUnsafeBytes(of: nonce.littleEndian) { data.append(contentsOf: $0) }
    send(data)
  }

  func send(_ data: Data) {
    socket.sendFrame(opcode: WebSocketOpcode.binary.rawValue, data)
  }

  /// REJECT with `reason` (the connection stays open).
  func reject(_ reason: UInt8) {
    send(Data([0x82, reason]))
    record("sent reject")
  }

  /// A close frame with `code`, as the server ends a stream.
  func close(code: UInt16) {
    socket.sendFrame(opcode: WebSocketOpcode.close.rawValue, WebSocketFrameEncoder.closePayload(code: code))
    record("sent close \(code)")
    waitUntilClosed()
  }

  /// Gone without a close frame, as a network failure.
  func drop() {
    socket.drop()
    record("dropped")
  }

  /// Reads until the client closes (a close frame or the end of the connection).
  func waitUntilClosed() {
    while let frame = reader.withLock({ $0.next(socket) }), frame.opcode != WebSocketOpcode.close.rawValue {}
    record("closed")
  }

  func record(_ entry: String) {
    server.record("data \(index) \(entry)")
  }
}

/// A connected socket. Writes are serialized; reads happen on the connection's own thread.
final class MockSocket: Sendable {
  private enum Life {
    case open, dropped, closed
  }

  let fd: Int32
  private let life = Mutex(Life.open)

  init(fd: Int32) {
    self.fd = fd
    // A write never blocks a test (or `stop()`) for long.
    var limit = timeval(tv_sec: 5, tv_usec: 0)
    setsockopt(fd, SOL_SOCKET, SO_SNDTIMEO, &limit, socklen_t(MemoryLayout<timeval>.size))
  }

  func write(_ data: Data) {
    life.withLock { life in
      guard life == .open else { return }
      data.withUnsafeBytes { raw in
        var offset = 0
        while offset < raw.count {
          let sent = Darwin.send(fd, raw.baseAddress! + offset, raw.count - offset, 0)
          guard sent > 0 else { return }
          offset += sent
        }
      }
    }
  }

  func sendText(_ json: JSONValue) {
    guard let data = try? json.serialized() else { return }
    sendFrame(opcode: WebSocketOpcode.text.rawValue, data)
  }

  /// One unmasked server frame.
  func sendFrame(opcode: UInt8, _ payload: Data) {
    var frame = Data([0x80 | opcode])
    if payload.count < 126 {
      frame.append(UInt8(payload.count))
    } else if payload.count <= 0xFFFF {
      frame.append(126)
      frame.append(UInt8(payload.count >> 8))
      frame.append(UInt8(payload.count & 0xFF))
    } else {
      frame.append(127)
      for shift in stride(from: 56, through: 0, by: -8) {
        frame.append(UInt8((UInt64(payload.count) >> UInt64(shift)) & 0xFF))
      }
    }
    write(frame + payload)
  }

  func read() -> Data? {
    var buffer = [UInt8](repeating: 0, count: 65536)
    let count = recv(fd, &buffer, buffer.count, 0)
    guard count > 0 else { return nil }
    return Data(buffer[0 ..< count])
  }

  /// Ends the connection both ways without a close frame.
  func drop() {
    life.withLock { life in
      guard life == .open else { return }
      life = .dropped
      Darwin.shutdown(fd, SHUT_RDWR)
    }
  }

  /// When the connection's thread is done with it. Afterwards nothing touches the descriptor.
  func finish() {
    life.withLock { life in
      if life == .open { Darwin.shutdown(fd, SHUT_RDWR) }
      if life != .closed { Darwin.close(fd) }
      life = .closed
    }
  }
}

/// The HTTP head, then client frames, from one socket.
struct FrameReader {
  private var pending = Data()
  private var decoder = WebSocketFrameDecoder()

  mutating func readHead(_ socket: MockSocket) -> String? {
    let terminator = Data("\r\n\r\n".utf8)
    while !pending.contains(terminator) {
      guard let data = socket.read() else { return nil }
      pending.append(data)
    }
    let range = pending.range(of: terminator)!
    let head = String(bytes: pending[..<range.lowerBound], encoding: .utf8) ?? ""
    decoder.append(Data(pending[range.upperBound...]))
    pending = Data()
    return head
  }

  mutating func next(_ socket: MockSocket) -> WebSocketFrame? {
    while true {
      do {
        if let frame = try decoder.nextFrame() { return frame }
      } catch {
        return nil
      }
      guard let data = socket.read() else { return nil }
      decoder.append(data)
    }
  }
}
