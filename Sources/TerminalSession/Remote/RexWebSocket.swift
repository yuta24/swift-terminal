import Foundation
import Network

/// A client WebSocket over a Unix-domain socket (how the Rex Mac app's server is reached).
/// All mutable state lives on `queue`. `messages` yields data/control-less messages; pings are
/// answered here and a close ends the stream (with an error unless the code is 1000).
public final class RexWebSocket: @unchecked Sendable {
  public let messages: AsyncThrowingStream<WebSocketMessage, Error>
  private let continuation: AsyncThrowingStream<WebSocketMessage, Error>.Continuation
  private let queue = DispatchQueue(label: "swift-terminal.rex.websocket")
  private let socketPath: String
  private let resource: String
  private let subprotocol: String
  private let key = WebSocketHandshake.makeKey()
  private var connection: NWConnection?
  private var handshakeBuffer = Data()
  private var handshakeDone = false
  private var requestSent = false
  private var connectWaiter: CheckedContinuation<Void, Error>?
  private var decoder: WebSocketFrameDecoder
  private var assembler = WebSocketMessageAssembler()
  private var finished = false
  private var started = false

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
      queue.async { [weak self] in
        guard let self else {
          waiter.resume(throwing: RexError.connectionClosed("websocket released"))
          return
        }
        guard !started else {
          waiter.resume(throwing: RexError.protocolViolation("websocket already started"))
          return
        }
        started = true
        connectWaiter = waiter
        let connection = NWConnection(to: .unix(path: socketPath), using: .tcp)
        self.connection = connection
        connection.stateUpdateHandler = { [weak self] state in self?.stateChanged(state) }
        connection.start(queue: queue)
        queue.asyncAfter(deadline: .now() + timeout) { [weak self] in
          guard let self, !handshakeDone else { return }
          finish(RexError.timeout("websocket connect to \(resource)"))
        }
      }
    }
  }

  public func sendText(_ text: String) {
    queue.async { self.write(.text, Data(text.utf8)) }
  }

  public func sendBinary(_ data: Data) {
    queue.async { self.write(.binary, data) }
  }

  /// Drops the connection without a close frame, as a network failure would. The server keeps
  /// the client (and data stream) for a resume. Used by reconnect tests.
  public func drop() {
    queue.async { self.finish(RexError.connectionClosed("connection dropped")) }
  }

  public func close(code: UInt16 = 1000) {
    queue.async {
      guard !self.finished else { return }
      self.write(.close, WebSocketFrameEncoder.closePayload(code: code)) { self.finish(nil) }
    }
  }

  // MARK: - Queue-confined

  private func stateChanged(_ state: NWConnection.State) {
    switch state {
    case .ready:
      guard !requestSent else { return }
      requestSent = true
      let request = WebSocketHandshake.request(path: resource, host: "localhost", key: key, subprotocol: subprotocol)
      connection?.send(content: request, completion: .contentProcessed { [weak self] error in
        if let error { self?.finish(error) }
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
      guard let self else { return }
      if let data, !data.isEmpty { handleBytes(data) }
      if let error {
        finish(error)
      } else if isComplete {
        finish(RexError.connectionClosed("end of stream"))
      } else if !finished {
        receiveNext()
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
      if let error { self?.finish(error) }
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
