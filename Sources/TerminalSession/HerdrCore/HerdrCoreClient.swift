import Foundation
import Network
import Synchronization

/// A single multiplexed connection per endpoint. Register channel handlers inside the RPC
/// completion, before decoding the next frame (the first paint can be in the same read).
actor HerdrCoreClient {
  struct Entry {
    weak var client: HerdrCoreClient?
  }

  private static let clients = Mutex([String: Entry]())
  nonisolated static func shared(path: String) -> HerdrCoreClient {
    clients.withLock { entries in
      if let client = entries[path]?.client { return client }
      entries = entries.filter { $0.value.client != nil }
      let client = HerdrCoreClient(path: path)
      entries[path] = Entry(client: client)
      return client
    }
  }

  typealias Reply = @Sendable (isolated HerdrCoreClient, Result<JSONValue, HCError>) -> Void
  private struct Request {
    let method: String
    let data: Data
    let owner: UUID?
    let reply: Reply
  }

  private enum LateReply { case discard, closeChannel }
  // A timed-out allocation can still succeed. Retain only its ID and cleanup action
  // for the lifetime of this connection, never its callback or its pane.
  private var lateReplies = [Int: LateReply]()
  private let path: String
  private let queue = DispatchSerialQueue(label: "swift-terminal.hc.socket")
  private var socket: NWConnection?
  private var negotiated = false
  private var buffer = Data()
  private var nextID = 1
  private var pending = [Int: Request]()
  var attempts = [UUID: HCAttempt]()
  var events = [UInt32: Data]()
  var channels = [UInt32: (HCAttempt, HCAttempt.Role)]()

  private init(path: String) {
    self.path = path
  }

  nonisolated var unownedExecutor: UnownedSerialExecutor {
    queue.asUnownedSerialExecutor()
  }

  nonisolated func enqueue(_ work: @escaping @Sendable (isolated HerdrCoreClient) -> Void) {
    queue.async { self.assumeIsolated(work) }
  }

  func call(_ method: String, _ params: [String: JSONValue] = [:]) async throws -> JSONValue {
    try await withCheckedThrowingContinuation { wait in
      request(method, params) { client, result in
        wait.resume(with: result)
        client.closeIfIdle()
      }
    }
  }

  func request(_ method: String, _ params: [String: JSONValue], owner: UUID? = nil, reply: @escaping Reply) {
    nextID += 1
    let id = nextID
    do {
      let message = try JSONValue.object(["jsonrpc": .string("2.0"), "id": .int(id),
                                          "method": .string(method), "params": .object(params)]).serialized()
      pending[id] = Request(method: method, data: message, owner: owner, reply: reply)
      if negotiated { sendRequest(id) }
      if socket == nil { connect() }
    } catch {
      reply(self, .failure(.invalid("Cannot encode request to herdr-core")))
    }
  }

  private func sendRequest(_ id: Int) {
    guard let request = pending[id] else { return }
    send(.data, channel: 0, request.data)
    queue.asyncAfter(deadline: .now() + 10) { [weak self] in
      self?.assumeIsolated { client in
        guard let expired = client.pending.removeValue(forKey: id) else { return }
        client.lateReplies[id] = expired.owner == nil ? .discard : .closeChannel
        expired.reply(client, .failure(.timedOut(expired.method)))
      }
    }
  }
}

// MARK: - Socket and frame dispatch

extension HerdrCoreClient {
  private func connect() {
    guard !path.isEmpty, path.utf8.count < MemoryLayout.size(ofValue: sockaddr_un().sun_path),
          !path.utf8.contains(0) else {
      fail(.invalid("Invalid herdr-core Unix socket path"))
      return
    }
    let connection = NWConnection(to: .unix(path: path), using: .tcp)
    socket = connection
    connection.stateUpdateHandler = { [weak self, weak connection] state in
      self?.assumeIsolated { client in
        guard let connection, client.socket === connection else { return }
        switch state {
        case .ready:
          let hello = #"{"jsonrpc":"2.0","id":1,"method":"hello","#
            + #""params":{"generation":1,"framed":true,"features":["resize_notifications"]}}"#
          client.write(Data((hello + "\n").utf8))
          client.read(connection)
        case .failed, .waiting, .cancelled: client.fail(.disconnected)
        default: break
        }
      }
    }
    connection.start(queue: queue)
    queue.asyncAfter(deadline: .now() + 10) { [weak self, weak connection] in
      self?.assumeIsolated { client in
        if let connection, client.socket === connection, !client.negotiated { client.fail(.disconnected) }
      }
    }
  }

  private func read(_ connection: NWConnection) {
    connection.receive(minimumIncompleteLength: 1, maximumLength: 65536) { [weak self] data, _, eof, error in
      self?.assumeIsolated { client in
        guard client.socket === connection else { return }
        do {
          if let data { try client.ingest(data) }
          guard client.socket === connection else { return }
          if eof || error != nil { client.fail(.disconnected) } else { client.read(connection) }
        } catch {
          client.fail(error as? HCError ?? .invalid("Invalid herdr-core response"))
        }
      }
    }
  }

  private func ingest(_ bytes: Data) throws {
    buffer.append(bytes)
    if !negotiated {
      guard let newline = buffer.firstIndex(of: 10) else {
        if buffer.count > HCFrame.limit { throw HCError.invalid("Invalid herdr-core hello") }
        return
      }
      let hello = try JSONValue.parse(buffer[..<newline])
      buffer = buffer.suffix(from: newline + 1)
      let result = hello["result"]
      let features = Set(result?["features"]?.array?.compactMap(\.string) ?? [])
      guard hello["id"]?.int == 1, result?["generation"]?.int == 1, result?["framed"]?.bool == true,
            features.isSuperset(of: ["attach", "events", "resize_notifications"]) else {
        throw HCError.invalid("herdr-core must support generation 1, framed attach and observer resize_notifications")
      }
      negotiated = true
      for id in pending.keys.sorted() {
        sendRequest(id)
      }
    }
    while let frame = try HCFrame.next(in: &buffer) {
      if frame.channel == 0 {
        guard frame.kind == .data else { throw HCError.invalid("Invalid herdr-core control frame") }
        try response(frame.payload)
      } else if let (attempt, role) = channels[frame.channel] {
        do {
          try deliver(frame, to: attempt, role: role)
        } catch {
          end(attempt, with: .failure(error as? HCError ?? .invalid("Invalid herdr-core channel payload")))
        }
      }
    }
  }

  private func response(_ data: Data) throws {
    let json = try JSONValue.parse(data)
    guard let id = json["id"]?.int else { throw HCError.invalid("Missing herdr-core response ID") }
    if let action = lateReplies.removeValue(forKey: id) {
      if action == .closeChannel, let number = json["result"]?["channel"]?.int,
         let channel = UInt32(exactly: number), channel > 0, channels[channel] == nil {
        send(.close, channel: channel)
      }
      return
    }
    guard let request = pending.removeValue(forKey: id) else {
      throw HCError.invalid("Unexpected herdr-core response ID")
    }
    if let error = json["error"] {
      request.reply(self, .failure(.rpc(error["data"]?["kind"]?.string ?? "", error["message"]?.string ?? "RPC error")))
    } else if let result = json["result"] {
      request.reply(self, .success(result))
    } else {
      request.reply(self, .failure(.invalid("Missing herdr-core RPC result")))
    }
  }

  func send(_ kind: HCFrame.Kind, channel: UInt32, _ data: Data = Data()) {
    write(HCFrame(channel: channel, kind: kind, payload: data).encoded())
  }

  private func write(_ data: Data) {
    guard let socket else { return }
    socket.send(content: data, completion: .contentProcessed { [weak self, weak socket] error in
      guard error != nil else { return }
      self?.assumeIsolated { client in
        if let socket, client.socket === socket { client.fail(.disconnected) }
      }
    })
  }

  func closeIfIdle() {
    if attempts.isEmpty, pending.values.allSatisfy({ $0.owner != nil }) {
      pending.removeAll()
      reset()
    }
  }

  private func reset() {
    lateReplies.removeAll()
    socket?.cancel()
    socket = nil
    buffer = Data()
    negotiated = false
  }

  private func fail(_ error: HCError) {
    let requests = pending.values
    let attached = attempts.values
    pending.removeAll()
    attempts.removeAll()
    channels.removeAll()
    events.removeAll()
    reset()
    for attempt in attached {
      attempt.notify(.failure(error))
    }
    for request in requests {
      request.reply(self, .failure(error))
    }
  }
}
