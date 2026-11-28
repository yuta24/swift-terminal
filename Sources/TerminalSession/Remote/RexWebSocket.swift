import Foundation
import Network

/// A client WebSocket over a Unix-domain socket (how the Rex Mac app's server is reached).
/// An actor whose executor is `queue`, which is also the `NWConnection`'s queue: its callbacks
/// enter the actor with `assumeIsolated`. `messages` yields data/control-less messages; pings are
/// answered here and a close ends the stream (with an error unless the code is 1000).
public actor RexWebSocket {
  nonisolated public let messages: AsyncThrowingStream<WebSocketMessage, Error>
  nonisolated private let continuation: AsyncThrowingStream<WebSocketMessage, Error>.Continuation
  nonisolated private let queue = DispatchSerialQueue(label: "swift-terminal.rex.websocket")
  nonisolated private let socketPath: String
  nonisolated private let resource: String
  nonisolated private let subprotocol: String
  nonisolated private let key = WebSocketHandshake.makeKey()
  private var connection: NWConnection?
  private var handshakeBuffer = Data()
  private var handshakeDone = false
  private var requestSent = false
  private var connectWaiter: CheckedContinuation<Void, Error>?
  private var decoder: WebSocketFrameDecoder
  private var assembler = WebSocketMessageAssembler()
  private var finished = false
  private var started = false

  nonisolated public var unownedExecutor: UnownedSerialExecutor {
    queue.asUnownedSerialExecutor()
  }

  public init(socketPath: String, resource: String, subprotocol: String, maxPayload: Int = 16 << 20) {
    self.socketPath = socketPath
    self.resource = resource
    self.subprotocol = subprotocol
    decoder = WebSocketFrameDecoder(maxPayload: maxPayload)
    let pair = AsyncThrowingStream<WebSocketMessage, Error>.makeStream()
    messages = pair.stream
    continuation = pair.continuation
  }

  public func connect(timeout: TimeInterval = 5) async throws {
    try await withCheckedThrowingContinuation { (waiter: CheckedContinuation<Void, Error>) in
      guard !started else {
        waiter.resume(throwing: RexError.protocolViolation("websocket already started"))
        return
      }
      // Closed before it started: it never connects.
      guard !finished else {
        waiter.resume(throwing: RexError.connectionClosed("closed before the handshake finished"))
        return
      }
      started = true
      connectWaiter = waiter
      let connection = NWConnection(to: .unix(path: socketPath), using: .tcp)
      self.connection = connection
      connection.stateUpdateHandler = { [weak self] state in
        self?.assumeIsolated { $0.stateChanged(state) }
      }
      connection.start(queue: queue)
      enqueue(after: .now() + timeout) { socket in
        guard !socket.handshakeDone else { return }
        socket.finish(RexError.timeout("websocket connect to \(socket.resource)"))
      }
    }
  }

  nonisolated public func sendText(_ text: String) {
    enqueue { $0.write(.text, Data(text.utf8)) }
  }

  nonisolated public func sendBinary(_ data: Data) {
    enqueue { $0.write(.binary, data) }
  }

  /// Drops the connection without a close frame, as a network failure would. The server keeps
  /// the client (and data stream) for a resume. Used by reconnect tests.
  nonisolated public func drop() {
    enqueue { $0.finish(RexError.connectionClosed("connection dropped")) }
  }

  nonisolated public func close(code: UInt16 = 1000) {
    enqueue { socket in
      guard !socket.finished else { return }
      // Not started yet: there is nothing to send a close frame on, and `connect` must not start.
      guard socket.connection != nil else {
        socket.finish(nil)
        return
      }
      // Holds the socket until the close frame is out, as before.
      socket.write(.close, WebSocketFrameEncoder.closePayload(code: code)) {
        self.assumeIsolated { $0.finish(nil) }
      }
    }
  }

  /// Runs `body` on the actor, after everything already queued (FIFO on `queue`).
  nonisolated private func enqueue(_ body: @escaping @Sendable (isolated RexWebSocket) -> Void) {
    queue.async { self.assumeIsolated(body) }
  }

  /// Like `enqueue`, at `deadline`, without keeping the socket alive until then.
  nonisolated private func enqueue(after deadline: DispatchTime,
                                   _ body: @escaping @Sendable (isolated RexWebSocket) -> Void) {
    queue.asyncAfter(deadline: deadline) { [weak self] in self?.assumeIsolated(body) }
  }

  // MARK: - Actor-isolated

  private func stateChanged(_ state: NWConnection.State) {
    switch state {
    case .ready:
      guard !requestSent else { return }
      requestSent = true
      let request = WebSocketHandshake.request(path: resource, host: "localhost", key: key, subprotocol: subprotocol)
      connection?.send(content: request, completion: .contentProcessed { [weak self] error in
        if let error { self?.assumeIsolated { $0.finish(error) } }
      })
      receiveNext()
    case let .failed(error), let .waiting(error):
      finish(error)
    case .cancelled:
      finish(nil)
    default:
      break
    }
  }

  private func receiveNext() {
    connection?.receive(minimumIncompleteLength: 1, maximumLength: 65536) { [weak self] data, _, isComplete, error in
      self?.assumeIsolated { socket in
        if let data, !data.isEmpty { socket.handleBytes(data) }
        if let error {
          socket.finish(error)
        } else if isComplete {
          socket.finish(RexError.connectionClosed("end of stream"))
        } else if !socket.finished {
          socket.receiveNext()
        }
      }
    }
  }

  private func handleBytes(_ data: Data) {
    guard !finished else { return }
    var payload = data
    if !handshakeDone {
      handshakeBuffer.append(data)
      do {
        guard let consumed = try WebSocketHandshake.consumeResponse(
          handshakeBuffer, key: key, subprotocol: subprotocol
        ) else { return }
        handshakeDone = true
        payload = Data(handshakeBuffer.dropFirst(consumed))
        handshakeBuffer = Data()
        connectWaiter?.resume()
        connectWaiter = nil
      } catch {
        finish(error)
        return
      }
    }
    decoder.append(payload)
    do {
      while let frame = try decoder.nextFrame() {
        if let message = try assembler.push(frame) { deliver(message) }
        if finished { return }
      }
    } catch {
      finish(error)
    }
  }

  private func deliver(_ message: WebSocketMessage) {
    switch message {
    case let .ping(payload):
      write(.pong, payload)
    case .pong:
      break
    case let .close(code, reason):
      write(.close, WebSocketFrameEncoder.closePayload(code: code ?? 1000))
      if code == nil || code == 1000 {
        finish(nil)
      } else {
        finish(RexError.closed(code: code ?? 0, reason: reason))
      }
    default:
      continuation.yield(message)
    }
  }

  private func write(_ opcode: WebSocketOpcode, _ payload: Data, then completion: (@Sendable () -> Void)? = nil) {
    guard let connection, handshakeDone || opcode == .close else { return }
    let frame = WebSocketFrameEncoder.encode(
      opcode: opcode, payload: payload, maskKey: WebSocketFrameEncoder.randomMaskKey()
    )
    connection.send(content: frame, completion: .contentProcessed { [weak self] error in
      if let error { self?.assumeIsolated { $0.finish(error) } }
      completion?()
    })
  }

  private func finish(_ error: Error?) {
    guard !finished else { return }
    finished = true
    connectWaiter?.resume(throwing: error ?? RexError.connectionClosed("closed before the handshake finished"))
    connectWaiter = nil
    if let error { continuation.finish(throwing: error) } else { continuation.finish() }
    connection?.cancel()
  }
}
