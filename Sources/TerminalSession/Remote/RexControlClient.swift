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

  /// What to do with `client_prompt_requested` (revision 24+).
  public enum PromptPolicy: Sendable {
    /// Reply `not_supported` at once, so the server asks another app or gives up.
    case decline
    /// Only deliver the event; the caller must reply with `client.reply`.
    case deliver
  }

  nonisolated public let events: AsyncStream<RexControlEvent>
  private let eventContinuation: AsyncStream<RexControlEvent>.Continuation
  private let socket: RexWebSocket
  private let promptPolicy: PromptPolicy
  private var sequencer = RexEventSequencer()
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

  /// Negotiated API revision (0 before welcome).
  public var apiRevision: Int {
    currentWelcome?.apiRevision ?? 0
  }

  private init(socket: RexWebSocket, promptPolicy: PromptPolicy) {
    self.socket = socket
    self.promptPolicy = promptPolicy
    let pair = AsyncStream<RexControlEvent>.makeStream()
    events = pair.stream
    eventContinuation = pair.continuation
  }

  /// - Parameter reconnectToken: the newest token from an earlier welcome, to get the same client back.
  public static func connect(
    socketPath: String = RexAPI.defaultSocketPath,
    client: ClientInfo = ClientInfo(),
    reconnectToken: String? = nil,
    promptPolicy: PromptPolicy = .decline,
    apiRevision: Int = RexAPI.revision,
    timeout: TimeInterval = 5
  ) async throws -> RexControlClient {
    let socket = RexWebSocket(
      socketPath: socketPath, resource: "/api/control", subprotocol: RexAPI.controlSubprotocol
    )
    let control = RexControlClient(socket: socket, promptPolicy: promptPolicy)
    do {
      let hello = try helloText(client: client, reconnectToken: reconnectToken, apiRevision: apiRevision)
      try await socket.connect(timeout: timeout)
      await control.startReading()
      socket.sendText(hello)
      _ = try await control.waitForWelcome(timeout: timeout)
    } catch {
      socket.close()
      throw error
    }
    return control
  }

  public func call(_ method: String, _ payload: JSONValue? = nil) async throws -> JSONValue {
    if let closedError { throw RexError.notSent("\(method): \(closedError)") }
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

  static func text(_ data: Data) -> String {
    String(bytes: data, encoding: .utf8) ?? ""
  }

  /// Drops the connection without a close frame (reconnect tests).
  nonisolated public func dropConnection() {
    socket.drop()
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
      case "welcome": handleWelcome(json)
      case "response": handleResponse(json)
      case "event": handleEvent(json)
      default: break
      }
    case .binary:
      finish(RexError.protocolViolation("binary message on the control connection"))
    default:
      break
    }
  }

  private func handleWelcome(_ json: JSONValue) {
    do {
      let parsed = try RexWelcome.parse(json)
      currentWelcome = parsed
      welcomeResult = .success(parsed)
      welcomeWaiter?.resume(returning: parsed)
      welcomeWaiter = nil
    } catch {
      failWelcome(error)
    }
  }

  private func handleResponse(_ json: JSONValue) {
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
  }

  private func handleEvent(_ json: JSONValue) {
    guard let seq = json["seq"]?.int, let payload = json["payload"] else { return }
    switch sequencer.accept(seq) {
    case .stale:
      return
    case let .gap(expected):
      eventContinuation.yield(.gap(expected: expected, received: seq))
    case .next:
      break
    }
    guard let event = RexControlEvent.parse(payload) else { return }
    if case let .promptRequested(prompt) = event, promptPolicy == .decline {
      declinePrompt(prompt.callID)
    }
    eventContinuation.yield(event)
  }

  private func declinePrompt(_ callID: String) {
    let reply = JSONValue.object([
      "call_id": .string(callID),
      "error": .object([
        "code": .string("not_supported"),
        "message": .string("swift-terminal cannot show prompts yet")
      ])
    ])
    Task { [weak self] in
      _ = try? await self?.call("client.reply", reply)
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

extension RexControlClient {
  /// The hello message. It must stay under 512 bytes. `apiRevision` below `RexAPI.revision` is
  /// for tests that pin an older revision.
  static func helloText(client: ClientInfo, reconnectToken: String?,
                        apiRevision: Int = RexAPI.revision) throws -> String {
    var hello: [String: JSONValue] = [
      "type": .string("hello"),
      "api_revision": .int(apiRevision),
      "api_min_revision": .int(min(RexAPI.minimumRevision, apiRevision)),
      "client": .object([
        "kind": .string(client.kind),
        "platform": .string(client.platform),
        "name": .string(String(client.name.prefix(64))),
        "version": .string(String(client.version.prefix(64)))
      ])
    ]
    if let reconnectToken { hello["reconnect_token"] = .string(reconnectToken) }
    let data = try JSONValue.object(hello).serialized()
    guard data.count < 512 else { throw RexError.protocolViolation("hello is 512 bytes or more") }
    return text(data)
  }
}
