import Foundation
import Synchronization

/// A shared control connection to one Rex session: attach, events, the newest `session.view`,
/// reconnect, and layout operations. Every pane (`RexRemoteSession`) of the session uses one
/// link and adds only its own data stream.
///
/// Users count themselves with `retain()` / `release()`; the last release closes the control
/// connection. The server keeps the layout; the link never changes it locally.
public final class RexSessionLink: Sendable {
  public enum Event: Sendable {
    /// A newer `session.view` (after `session_view_changed`, a gap, or a reconnect).
    case view(RexSessionView)
    /// The control connection with this `generation` dropped; a reconnect is running (until the
    /// link closes). `generation` tells which connection: an event handled late must not touch
    /// what was sent on a newer one.
    case connectionLost(generation: Int)
    /// A new control connection is up. `resumed` false means a new client (blocks must be claimed again
    /// and data streams are gone).
    case reconnected(resumed: Bool)
    case blockClosed(String)
    case sessionDestroyed
  }

  struct State {
    var control: RexControlClient?
    /// Bumped each time `control` is replaced (connect, reconnect, close), so a pane can tell
    /// whether an answer came on the connection that is current now.
    var controlGeneration = 0
    var view: RexSessionView?
    var sessionID: String?
    var down = false
    var closed = false
    var failed = false
    var references = 0
    var connectTask: Task<RexSessionView, Error>?
    var eventTask: Task<Void, Never>?
    /// Newest control reconnect token. A credential: never log it.
    var reconnectToken: String?
    var refresh = RexViewRefreshState()
    var handlers = [Int: @Sendable (Event) -> Void]()
    var nextHandler = 0
    var maxMessageBytes = 65536
    var apiRevision = 0
    var clientID: String?
    var counts = [String: Int]()
  }

  static let maxReconnectAttempts = 7

  /// What the first `connect` throws when the link closed before its attach came back.
  static let closedWhileAttaching = "Rex link closed"

  static func backoff(_ attempt: Int) -> Duration {
    .milliseconds(250 << min(max(attempt, 1), 5))
  }

  public let socketPath: String
  let requestedSessionID: String?
  let requestedLabel: String?
  let clientName: String
  let state = Mutex(State())
  /// Called once when the link closes (the registry drops it).
  let onClose = Mutex<(@Sendable () -> Void)?>(nil)

  public init(socketPath: String = RexAPI.defaultSocketPath, sessionID: String? = nil,
              sessionLabel: String? = nil, clientName: String = "swift-terminal") {
    self.socketPath = socketPath
    requestedSessionID = sessionID
    requestedLabel = sessionLabel
    self.clientName = clientName
  }

  // MARK: - State

  public var sessionID: String? {
    state.withLock { $0.sessionID }
  }

  /// The newest view seen (nil before the first `connect`).
  public var view: RexSessionView? {
    state.withLock { $0.view }
  }

  var control: RexControlClient? {
    state.withLock { $0.control }
  }

  var controlGeneration: Int {
    state.withLock { $0.controlGeneration }
  }

  public var isDown: Bool {
    state.withLock { $0.down }
  }

  public var isUsable: Bool {
    state.withLock { !$0.closed && !$0.failed }
  }

  public var maxMessageBytes: Int {
    state.withLock { $0.maxMessageBytes }
  }

  public var apiRevision: Int {
    state.withLock { $0.apiRevision }
  }

  public var clientID: String? {
    state.withLock { $0.clientID }
  }

  public func diagnostics() -> [String: Int] {
    state.withLock { $0.counts }
  }

  func count(_ key: String) {
    state.withLock { $0.counts[key, default: 0] += 1 }
  }

  public func retain() {
    state.withLock { $0.references += 1 }
  }

  public func release() {
    if releaseReference() { close() }
  }

  /// Drops one count. The last one marks the link closed under the same lock, so that
  /// `retainIfUsable()` never hands out a link whose `close()` is about to run. Returns whether
  /// this was the last count (the caller then calls `close()`).
  func releaseReference() -> Bool {
    state.withLock { state -> Bool in
      state.references = max(0, state.references - 1)
      guard state.references == 0 else { return false }
      state.closed = true
      return true
    }
  }

  /// Counts one more user, unless the link is closed (or closing) or failed. Checked and counted
  /// under one lock.
  func retainIfUsable() -> Bool {
    state.withLock { state -> Bool in
      guard !state.closed, !state.failed else { return false }
      state.references += 1
      return true
    }
  }

  /// Returns a token for `unsubscribe`.
  public func subscribe(_ handler: @escaping @Sendable (Event) -> Void) -> Int {
    state.withLock { state in
      state.nextHandler += 1
      state.handlers[state.nextHandler] = handler
      return state.nextHandler
    }
  }

  public func unsubscribe(_ token: Int) {
    state.withLock { _ = $0.handlers.removeValue(forKey: token) }
  }

  func emit(_ event: Event) {
    let handlers = state.withLock { Array($0.handlers.values) }
    for handler in handlers {
      handler(event)
    }
  }

  // MARK: - Connect

  /// Connects and attaches once; later callers share the result.
  @discardableResult
  public func connect() async throws -> RexSessionView {
    let task = state.withLock { state -> Task<RexSessionView, Error> in
      if let existing = state.connectTask { return existing }
      let created = Task { try await self.performConnect() }
      state.connectTask = created
      return created
    }
    return try await task.value
  }

  private func performConnect() async throws -> RexSessionView {
    var info = RexControlClient.ClientInfo()
    info.name = clientName
    let control = try await RexControlClient.connect(socketPath: socketPath, client: info)
    do {
      let welcome = await control.welcome
      let sessionID = try await resolveSession(control)
      let attach = try await control.call("session.attach", .object(["session_id": .string(sessionID)]))
      guard let viewJSON = attach["view"] else { throw RexError.protocolViolation("session.attach without a view") }
      let view = RexSessionView(json: viewJSON)
      // Closed while attaching (its last user let go): the control is not installed, as in the
      // reconnect's install.
      let installed = state.withLock { state -> Bool in
        guard !state.closed else { return false }
        state.control = control
        state.controlGeneration += 1
        state.reconnectToken = welcome?.reconnectToken
        state.sessionID = sessionID
        state.view = view
        state.maxMessageBytes = welcome?.maxMessageBytes ?? 65536
        state.apiRevision = welcome?.apiRevision ?? 0
        state.clientID = welcome?.clientID
        return true
      }
      guard installed else { throw RexError.connectionClosed(Self.closedWhileAttaching) }
      startEvents(control)
      return view
    } catch {
      await control.close()
      state.withLock { $0.failed = true }
      throw error
    }
  }

  private func resolveSession(_ control: RexControlClient) async throws -> String {
    if let requestedSessionID { return requestedSessionID }
    let list = try await control.call("session.list")
    let match = (list["sessions"]?.array ?? []).first { session in
      guard let label = requestedLabel else { return true }
      return session["label"]?.string == label || session["session_id"]?.string?.hasSuffix(label) == true
    }
    guard let id = match?["session_id"]?.string else {
      throw RexError.notFound(requestedLabel.map { "session \($0)" } ?? "any session")
    }
    return id
  }

  public func close() {
    let (control, task, events, callback) = state.withLock { state in
      defer {
        state.closed = true
        state.handlers.removeAll()
        state.control = nil
        state.controlGeneration += 1
      }
      return (state.control, state.connectTask, state.eventTask, onClose.withLock { $0 })
    }
    task?.cancel()
    events?.cancel()
    if let control { Task { await control.close() } }
    callback?()
  }

  /// Drops the control connection without a close frame, as a network failure would
  /// (reconnect tests).
  public func dropControl() {
    control?.dropConnection()
  }

  /// A request on the current control connection. `RexError.notSent` if there is none, so the
  /// caller may try again after `.reconnected`.
  public func call(_ method: String, _ payload: JSONValue? = nil) async throws -> JSONValue {
    guard let control = state.withLock({ $0.down ? nil : $0.control }) else {
      throw RexError.notSent("\(method): no control connection")
    }
    return try await control.call(method, payload)
  }
}

extension RexSessionLink {
  /// The control connection a pane's request goes on, with what identifies it, read under one
  /// lock. A pane compares `generation` again when the answer arrives.
  struct CurrentControl {
    let control: RexControlClient
    let generation: Int
    let clientID: String?
  }

  /// The current control connection, or nil while it is down or closed: an answer that arrives
  /// meanwhile is not taken as current, and a request is left for after the reconnect.
  var currentControl: CurrentControl? {
    state.withLock { state in
      guard !state.down, !state.closed, let control = state.control else { return nil }
      return CurrentControl(control: control, generation: state.controlGeneration, clientID: state.clientID)
    }
  }
}

/// Decides when to call `session.view` again. Pure, so it can be tested without a server.
struct RexViewRefreshState: Equatable {
  /// A `session.view` call is running.
  var inFlight = false
  /// Refresh again once the running call returns.
  var again = false
  /// The highest revision any event announced.
  var announced = -1

  /// Returns whether to start a call now.
  mutating func request(revision: Int?, held: Int) -> Bool {
    if let revision {
      announced = max(announced, revision)
      guard revision > held else { return false }
    }
    if inFlight {
      again = true
      return false
    }
    inFlight = true
    return true
  }

  /// Returns whether to start another call after one returned with `fetched` (nil: failed).
  mutating func finished(fetched: Int?) -> Bool {
    inFlight = false
    let stale = fetched.map { $0 < announced } ?? false
    defer { again = false }
    guard again || stale else { return false }
    inFlight = true
    return true
  }
}
