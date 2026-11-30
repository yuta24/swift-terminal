import Foundation
import GhosttyVt
import Synchronization

public struct RexTarget: Sendable {
  public var sessionID: String?
  public var sessionLabel: String?
  public var blockID: String?
  /// With `blockID`: fail instead of falling back to another terminal block.
  public var exactBlock: Bool

  public init(sessionID: String? = nil, sessionLabel: String? = nil, blockID: String? = nil,
              exactBlock: Bool = false) {
    self.sessionID = sessionID
    self.sessionLabel = sessionLabel
    self.blockID = blockID
    self.exactBlock = exactBlock
  }
}

public struct RexAttachment: Sendable {
  public var sessionID: String
  public var sessionLabel: String
  public var blockID: String
  public var blockLabel: String?
  public var columns: Int
  public var rows: Int
  public var apiRevision: Int
}

/// One pane of a Rex session shown in a local Ghostty terminal: its own data connection for the
/// snapshot and live PTY bytes, on the session's shared control connection (`RexSessionLink`).
///
/// Conforms to `TerminalSessionProtocol` in `RexRemoteSession+Terminal.swift`. The mirror's
/// `write` hook forwards only encoder output: the server's own terminal already answers queries
/// (DSR, DA, ...).
///
/// An actor whose executor is `queue`: its state, the `VTScreen` and the screen's callbacks all
/// run there. The synchronous `TerminalSessionProtocol` methods and the stream callbacks enter it
/// with `enqueue`, which keeps their order (FIFO on `queue`); a `Task` per call would not.
public actor RexRemoteSession {
  let programStatus = ProgramStatusUpdates()
  nonisolated let socketPath: String
  nonisolated private let target: RexTarget
  nonisolated let clientName: String
  nonisolated let link: RexSessionLink
  nonisolated private let linkReleased = Mutex(false)
  nonisolated private let subscription = Mutex<Int?>(nil)
  nonisolated let queue = DispatchSerialQueue(label: "swift-terminal.rex.session")
  /// Set on `queue` only (per session), so the synchronous readers can tell that they already
  /// run on the actor and must not `queue.sync` into it again.
  nonisolated let queueKey = DispatchSpecificKey<Bool>()
  /// Programs' clipboard writes seen by the mirror go to this Mac's clipboard by the local
  /// policy; reads are not answered (`install`). Closed off the actor so that it denies an
  /// open write confirmation even while the actor is busy.
  nonisolated let clipboard = ClipboardGate()
  var screen: VTScreen?
  var filter: RexStreamFilter?
  var receive: (@Sendable (SessionEvent) -> Void)?
  private var framePending = false
  var closed = false
  var messageCounts = [String: Int]()
  private var childExitCode: Int?
  nonisolated let ownership: RexOwnership
  var maxMessageBytes = 65536
  var forwardingInput = false
  var appColors = [String: String]()
  var remoteTheme = [String: String]()
  var requestedSize: TerminalGridSize?
  var sentSize: TerminalGridSize?
  var resizeScheduled = false
  var writes = RexWriteQueue()
  /// `own_block` was asked for and no answer was taken yet (none sent, or one lost with its
  /// control connection): the reconnect asks again.
  var claimPending = false
  /// An `own_block` is out (at most one per pane).
  var claimRunning = false
  /// Asked to claim while one was out: the running claim sends once more unless answered.
  var claimAgain = false
  /// The task that runs the claim last reserved (`runClaims`). Closing waits for it before
  /// `disown_block`, so that the disown goes after an `own_block` already sent.
  var claimTask: Task<Void, Never>?
  /// `connect` (or `start`) ran: a pane connects once.
  var connectStarted = false
  var connectTask: Task<Void, Never>?
  /// Every data stream attempt not closed yet, by `RexStreamAttempt.id`: the live one and one
  /// being opened. `finishClose` closes them all.
  var attempts = [Int: RexStreamAttempt]()
  var lastAttemptID = 0
  /// The installed (live) attempt. Stream callbacks carry their attempt's ID and count only
  /// while it is this one.
  var currentAttempt: Int?
  /// Tests only: runs when opening a stream passed its last check, just before it returns (to
  /// cancel at the latest moment).
  var openedForTesting: (@Sendable () -> Void)?
  /// Tests only: starts the claim a reconnect reserved, in place of a new `Task` (to start it
  /// late). It must call `run` once.
  var claimTaskForTesting: (@Sendable (_ run: @escaping @Sendable () async -> Void) -> Void)?
  /// Starting the stream over (new ticket, fresh snapshot).
  var restartTask: Task<Void, Never>?
  /// Restarts in a row without a stream that lasted; picks the first backoff.
  var restartCount = 0
  /// The status last sent with `SessionEvent.status`.
  var statusText: String?
  /// Set for a block that cannot be shown: the placeholder's detail line (flavor), redrawn on resize.
  var placeholderDetail: String?

  var sessionID = ""
  var blockID = ""

  /// - Parameter link: the session's shared control connection. Without one, the pane makes its
  ///   own (and closes it with the pane).
  public init(socketPath: String = RexAPI.defaultSocketPath, target: RexTarget = RexTarget(),
              clientName: String = "swift-terminal", ownership: RexOwnership = .observe,
              link: RexSessionLink? = nil) {
    self.socketPath = socketPath
    self.ownership = ownership
    self.target = target
    self.clientName = clientName
    if let link {
      self.link = link
    } else {
      self.link = RexSessionLink(
        socketPath: socketPath, sessionID: target.sessionID, sessionLabel: target.sessionLabel,
        clientName: clientName
      )
      self.link.retain()
    }
    queue.setSpecific(key: queueKey, value: true)
  }

  nonisolated public var unownedExecutor: UnownedSerialExecutor {
    queue.asUnownedSerialExecutor()
  }

  /// Attempts need no closing here: a running pump or `openStream` holds the session.
  deinit {
    releaseLink()
  }

  /// Connects this pane: its block, data stream and snapshot. Once per pane; a second call
  /// throws `RexError.protocolViolation` and changes nothing. On failure the pane is closed.
  public func connect(receive: @escaping @Sendable (SessionEvent) -> Void = { _ in }) async throws -> RexAttachment {
    try beginConnect(receive: receive)
    do {
      return try await attach()
    } catch {
      finishClose()
      throw error
    }
  }

  static let connectedTwice = "Rex pane connects once"

  /// The once-per-pane part of `connect` and `start`.
  func beginConnect(receive: @escaping @Sendable (SessionEvent) -> Void) throws {
    guard !connectStarted else { throw RexError.protocolViolation(Self.connectedTwice) }
    try ensureStillOpen()
    connectStarted = true
    self.receive = receive
  }

  /// `connect`'s work, without closing on failure (the caller does).
  func attach() async throws -> RexAttachment {
    do {
      let attached = try await link.connect()
      try ensureStillOpen()
      let view = link.view ?? attached
      if target.exactBlock, let other = view.nonTerminalBlock(id: target.blockID) {
        throw RexError.notTerminal(blockID: other.blockID, flavor: other.flavor ?? other.creatorName)
      }
      guard let sessionID = link.sessionID,
            let block = view.preferredTerminalBlock(id: target.blockID, exact: target.exactBlock) else {
        throw RexError.notFound("terminal block in session \(link.sessionID ?? "?")")
      }
      self.sessionID = sessionID
      blockID = block.blockID

      let opened = try await openStream()
      let attachment = RexAttachment(
        sessionID: sessionID,
        sessionLabel: view.label ?? "",
        blockID: block.blockID,
        blockLabel: block.label,
        columns: opened.screen.columns,
        rows: opened.screen.rowCount,
        apiRevision: link.apiRevision
      )
      install(opened)
      let token = link.subscribe { [weak self] event in
        self?.enqueue { $0.handleLink(event) }
      }
      subscription.withLock { $0 = token }
      return attachment
    }
  }

  nonisolated public func currentFrame() -> TerminalFrame? {
    readSynchronously { $0.screen?.frame() }
  }

  /// Counts of `rex1` message types seen so far, plus `child_exited` status, for diagnostics.
  nonisolated public func diagnostics() -> [String: Int] {
    readSynchronously { session in
      var counts = session.messageCounts
      if let childExitCode = session.childExitCode { counts["exit_code"] = childExitCode }
      counts.merge(session.link.diagnostics()) { pane, _ in pane }
      if session.writes.droppedBytes > 0 { counts["dropped_input_bytes"] = session.writes.droppedBytes }
      return counts
    }
  }

  /// Polls off the actor: `predicate` is the caller's code and may call `currentFrame()` or
  /// `diagnostics()`; only taking the frame runs on the actor.
  nonisolated public func waitForFrame(timeout: TimeInterval,
                                       where predicate: @Sendable (TerminalFrame) -> Bool) async -> TerminalFrame? {
    let deadline = Date().addingTimeInterval(timeout)
    while Date() < deadline {
      if let frame = await screenFrame(), predicate(frame) { return frame }
      try? await Task.sleep(for: .milliseconds(50))
    }
    if let frame = await screenFrame(), predicate(frame) { return frame }
    return nil
  }

  private func screenFrame() -> TerminalFrame? {
    screen?.frame()
  }

  /// `client.key`: Lua bindings get the first chance; returns whether one took the key.
  @discardableResult
  public func sendKey(_ key: RexKeyEvent) async throws -> Bool {
    guard let control else { throw RexError.connectionClosed("not connected") }
    let result = try await control.call("client.key", .object([
      "session_id": .string(sessionID),
      "block_id": .string(blockID),
      "key": key.json
    ]))
    return result["handled"]?.bool ?? false
  }

  /// Types text one key at a time; characters without a US-layout key go through
  /// `com.superlogical.terminal.write`.
  public func type(_ text: String) async throws {
    guard let control else { throw RexError.connectionClosed("not connected") }
    for character in text {
      if let key = RexKeyEvent.character(character) {
        try await sendKey(key)
      } else {
        _ = try await control.call("com.superlogical.terminal.write", .object([
          "session_id": .string(sessionID),
          "block_id": .string(blockID),
          "args": .object(["data": .string(String(character))])
        ]))
      }
    }
  }

  /// Drops both connections without close frames, as a network failure would; the session
  /// reconnects (control token, data RESUME). For tests and diagnostics.
  nonisolated public func simulateConnectionDrop() {
    enqueue { session in
      session.liveSocket?.drop()
      session.link.dropControl()
    }
  }

  /// Drops both connections and forgets the control reconnect token, as if the client had been
  /// away longer than the server keeps it: the link comes back as a new client and every pane
  /// starts its stream over with a new ticket and a fresh snapshot. For tests and diagnostics.
  nonisolated public func simulateClientExpiry() {
    link.forgetReconnectToken()
    simulateConnectionDrop()
  }

  /// The newest `session.view` seen by the shared link.
  nonisolated public func currentView() -> RexSessionView? {
    link.view
  }

  /// Closes the pane on the actor, after everything already queued.
  nonisolated public func close() {
    clipboard.close()
    enqueue { $0.finishClose() }
  }

  /// Closes the pane: every data stream attempt (socket, pump, snapshot wait), the restart, and
  /// this pane's claim and count on the link. Once; later calls do nothing.
  func finishClose() {
    guard !closed else { return }
    closed = true
    connectTask?.cancel()
    restartTask?.cancel()
    restartTask = nil
    closeAllAttempts()
    screen = nil
    // Leave the session and block running; only give up the claim and this pane's count on the link.
    let release = releasePayload()
    let link = link
    let claim = claimTask
    Task { [weak self] in
      // After the claim's task: an `own_block` it sent goes to the control actor first, and the
      // disown after its answer (closed now, the task sends nothing new). The two tasks' priorities
      // would otherwise pick the order.
      await claim?.value
      if let release { _ = try? await link.call("session.disown_block", release) }
      self?.releaseLink()
    }
  }
}

extension RexRemoteSession {
  /// The session's current control connection (replaced on reconnect).
  nonisolated var control: RexControlClient? {
    link.control
  }

  nonisolated var controlDown: Bool {
    link.isDown
  }

  /// Gives back this pane's count on the link, once.
  nonisolated private func releaseLink() {
    let first = linkReleased.withLock { released -> Bool in
      defer { released = true }
      return !released
    }
    if first {
      if let token = subscription.withLock({ $0 }) { link.unsubscribe(token) }
      link.release()
    }
  }

  // MARK: - Stream handling

  func ingest(_ data: Data) {
    guard !closed, let screen, let output = filter?.consume(data) else { return }
    if !output.passthrough.isEmpty { screen.feed(output.passthrough) }
    for message in output.messages {
      apply(message, to: screen)
    }
    schedulePublish()
  }

  private func apply(_ message: RexStreamMessage, to screen: VTScreen) {
    switch message {
    case let .resize(columns, rows, cellWidth, cellHeight, _):
      messageCounts["resize", default: 0] += 1
      if columns > 0, rows > 0 {
        // Keep this view's cell size when known; the owner's pixels may differ.
        screen.resize(columns: columns, rows: rows,
                      cellWidth: requestedSize?.cellWidth ?? max(cellWidth, 1),
                      cellHeight: requestedSize?.cellHeight ?? max(cellHeight, 1))
      }
    case let .theme(theme):
      messageCounts["theme", default: 0] += 1
      var values = [String: String]()
      if let value = theme.foreground { values["foreground"] = Self.hex(value) }
      if let value = theme.background { values["background"] = Self.hex(value) }
      if let value = theme.cursor { values["cursor-color"] = Self.hex(value) }
      for entry in theme.palette {
        let parts = entry.split(separator: "=", maxSplits: 1)
        if parts.count == 2, let index = Int(parts[0]) { values["palette:\(index)"] = Self.hex(String(parts[1])) }
      }
      remoteTheme = values
      screen.configureColors(mergedColors())
    case let .childExited(code):
      messageCounts["child_exited", default: 0] += 1
      childExitCode = code
      if let receive { programStatus.programExited(receive: receive) }
      receive?(.exited(UInt32(truncatingIfNeeded: code), 0))
    case let .unknown(type):
      messageCounts["unknown:\(type)", default: 0] += 1
    }
  }

  private static func hex(_ value: String) -> String {
    value.hasPrefix("#") ? value : "#" + value
  }

  func schedulePublish() {
    guard !framePending else { return }
    framePending = true
    enqueue(after: .milliseconds(8)) { session in
      session.framePending = false
      guard !session.closed, let screen = session.screen else { return }
      screen.updateSearch()
      session.receive?(.frame(screen.frame()))
    }
  }

  /// The stream ended and could not be resumed: start over with a new ticket when that can help.
  func connectionEnded(_ error: Error?, attempt: Int) {
    guard !closed, attempt == currentAttempt else { return }
    guard RexDataStreamState.canRestart(after: error), link.isUsable, link.view?.block(blockID) != nil else {
      // Not resumed or restarted: the attempt is done.
      endAttempt(attempt)
      receive?(.error(error.map { "\($0)" } ?? "Rex data connection closed"))
      return
    }
    restartStream()
  }
}

/// A one-shot async value: resolved once, awaited with a timeout.
actor RexOneShot<Value: Sendable> {
  private var result: Result<Value, Error>?
  private var waiter: CheckedContinuation<Value, Error>?

  func resolve(_ outcome: Result<Value, Error>) {
    guard result == nil else { return }
    result = outcome
    waiter?.resume(with: outcome)
    waiter = nil
  }

  func value(timeout: TimeInterval) async throws -> Value {
    if let result { return try result.get() }
    let timer = Task { [weak self] in
      try? await Task.sleep(for: .seconds(timeout))
      await self?.resolve(.failure(RexError.timeout("data handshake")))
    }
    defer { timer.cancel() }
    return try await withCheckedThrowingContinuation { waiter = $0 }
  }
}
