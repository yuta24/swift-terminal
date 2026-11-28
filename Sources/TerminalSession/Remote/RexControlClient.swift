import Foundation

/// The Rex control connection (`/api/control`): hello/welcome, request/response, events.
public actor RexControlClient {
  public struct ClientInfo: Sendable {
    public var kind = "app"
    public var platform = "macos"
    public var name = "swift-terminal"
    public var version = "0.0.0"
    public init() {}
  }

  public struct Event: Sendable {
    public var seq: Int
    public var payload: JSONValue
  }

  nonisolated public let events: AsyncStream<Event>
  private let eventContinuation: AsyncStream<Event>.Continuation
  private let socket: RexWebSocket
  private var nextRequestID = 1
  private var pending = [String: CheckedContinuation<JSONValue, Error>]()
  private var welcomeResult: Result<RexWelcome, Error>?
  private var welcomeWaiter: CheckedContinuation<RexWelcome, Error>?
  private var readTask: Task<Void, Never>?
  private var closedError: Error?

  private var currentWelcome: RexWelcome?

  public var welcome: RexWelcome? {
    currentWelcome
  }

  private init(socket: RexWebSocket) {
    self.socket = socket
    let pair = AsyncStream<Event>.makeStream()
    events = pair.stream
    eventContinuation = pair.continuation
  }

  public static func connect(
    socketPath: String = RexAPI.defaultSocketPath,
    client: ClientInfo = ClientInfo(),
    timeout: TimeInterval = 5
  ) async throws -> RexControlClient {
    let socket = RexWebSocket(
      socketPath: socketPath, resource: "/api/control", subprotocol: RexAPI.controlSubprotocol
    )
    let control = RexControlClient(socket: socket)
    do {
      try await socket.connect(timeout: timeout)
      await control.startReading()
      let hello = JSONValue.object([
        "type": .string("hello"),
        "api_revision": .int(RexAPI.revision),
        "api_min_revision": .int(RexAPI.revision),
        "client": .object([
          "kind": .string(client.kind),
          "platform": .string(client.platform),
          "name": .string(client.name),
          "version": .string(client.version)
        ])
      ])
      let data = try hello.serialized()
      guard data.count < 512 else { throw RexError.protocolViolation("hello is 512 bytes or more") }
      socket.sendText(Self.text(data))
      _ = try await control.waitForWelcome(timeout: timeout)
    } catch {
      socket.close()
      throw error
    }
    return control
  }

  public func call(_ method: String, _ payload: JSONValue? = nil) async throws -> JSONValue {
    if let closedError { throw closedError }
    let id = String(nextRequestID)
    nextRequestID += 1
    var request: [String: JSONValue] = [
      "type": .string("request"), "id": .string(id), "method": .string(method)
    ]
    if let payload { request["payload"] = payload }
    let text = try Self.text(JSONValue.object(request).serialized())
    return try await withCheckedThrowingContinuation { continuation in
      pending[id] = continuation
      socket.sendText(text)
    }
  }

  private static func text(_ data: Data) -> String {
    String(bytes: data, encoding: .utf8) ?? ""
  }

  public func close() {
    socket.close()
    readTask?.cancel()
    finish(RexError.connectionClosed("closed by client"))
  }

  // MARK: - Actor-isolated

  private func startReading() {
    let messages = socket.messages
    readTask = Task { [weak self] in
      do {
        for try await message in messages {
          await self?.handle(message)
        }
        await self?.finish(RexError.connectionClosed("server closed the connection"))
      } catch {
        await self?.finish(error)
      }
    }
  }

  private func waitForWelcome(timeout: TimeInterval) async throws -> RexWelcome {
    if let welcomeResult { return try welcomeResult.get() }
    let timer = Task { [weak self] in
      try? await Task.sleep(for: .seconds(timeout))
      await self?.failWelcome(RexError.timeout("welcome"))
    }
    defer { timer.cancel() }
    return try await withCheckedThrowingContinuation { welcomeWaiter = $0 }
  }

  private func failWelcome(_ error: Error) {
    guard welcomeResult == nil else { return }
    welcomeResult = .failure(error)
    welcomeWaiter?.resume(throwing: error)
    welcomeWaiter = nil
  }

  private func handle(_ message: WebSocketMessage) {
    switch message {
    case let .text(text):
      guard let json = try? JSONValue.parse(Data(text.utf8)), let type = json["type"]?.string else { return }
      switch type {
      case "welcome":
        do {
          let parsed = try RexWelcome.parse(json)
          currentWelcome = parsed
          welcomeResult = .success(parsed)
          welcomeWaiter?.resume(returning: parsed)
          welcomeWaiter = nil
        } catch {
          failWelcome(error)
        }
      case "response":
        guard let id = json["id"]?.string, let continuation = pending.removeValue(forKey: id) else { return }
        if let failure = json["error"], failure != .null {
          continuation.resume(throwing: RexError.remote(
            code: failure["code"]?.string ?? "internal",
            status: failure["status"]?.int ?? 500,
            message: failure["message"]?.string ?? ""
          ))
        } else {
          continuation.resume(returning: json["payload"] ?? .null)
        }
      case "event":
        if let seq = json["seq"]?.int, let payload = json["payload"] {
          eventContinuation.yield(Event(seq: seq, payload: payload))
        }
      default:
        break
      }
    case .binary:
      finish(RexError.protocolViolation("binary message on the control connection"))
    default:
      break
    }
  }

  private func finish(_ error: Error) {
    guard closedError == nil else { return }
    closedError = error
    failWelcome(error)
    for continuation in pending.values {
      continuation.resume(throwing: error)
    }
    pending.removeAll()
    eventContinuation.finish()
  }
}
