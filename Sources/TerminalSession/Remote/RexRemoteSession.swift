import Foundation
import GhosttyVt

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
public final class RexRemoteSession: @unchecked Sendable {
  let socketPath: String
  private let target: RexTarget
  let clientName: String
  let link: RexSessionLink
  fileprivate let linkReleased = RexLocked(false)
  fileprivate let subscription = RexLocked<Int?>(nil)
  let queue = DispatchQueue(label: "swift-terminal.rex.session")
  // Confined to `queue`.
  var screen: VTScreen?
  private var filter: RexStreamFilter?
  var receive: (@Sendable (SessionEvent) -> Void)?
  private var framePending = false
  var closed = false
  var messageCounts = [String: Int]()
  private var childExitCode: Int?
  let ownership: RexOwnership
  var maxMessageBytes = 65536
  var forwardingInput = false
  var appColors = [String: String]()
  var remoteTheme = [String: String]()
  var requestedSize: RexGridSize?
  var sentSize: RexGridSize?
  var resizeScheduled = false
  var writes = RexWriteQueue()
  /// Bumped on every new connection, so late answers from an old one are ignored.
  var connectionGeneration = 0
  var connectTask: Task<Void, Never>?
  var pump: Task<Void, Never>?
  /// Bumped each time a data stream is installed or given up, so callbacks from an older stream
  /// are ignored. Confined to `queue`.
  var streamGeneration = 0
  /// Starting the stream over (new ticket, fresh snapshot). Confined to `queue`.
  var restartTask: Task<Void, Never>?
  /// Restarts in a row without a stream that lasted; picks the first backoff.
  var restartCount = 0
  /// The status last sent with `SessionEvent.status`.
  var statusText: String?
  /// Set for a block that cannot be shown: the placeholder's detail line (flavor), redrawn on resize.
  var placeholderDetail: String?
  fileprivate let dataSocketBox = RexLocked<RexWebSocket?>(nil)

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
  }

  deinit {
    pump?.cancel()
    releaseLink()
  }

  public func connect(receive: @escaping @Sendable (SessionEvent) -> Void = { _ in }) async throws -> RexAttachment {
    queue.sync { self.receive = receive }
    do {
      let attached = try await link.connect()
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
      queue.sync { self.install(opened) }
      subscription.value = link.subscribe { [weak self] event in
        guard let self else { return }
        queue.async { self.handleLink(event) }
      }
      return attachment
    } catch {
      close()
      throw error
    }
  }

  public func currentFrame() -> TerminalFrame? {
    queue.sync { screen?.frame() }
  }

  /// Counts of `rex1` message types seen so far, plus `child_exited` status, for diagnostics.
  public func diagnostics() -> [String: Int] {
    queue.sync {
      var counts = messageCounts
      if let childExitCode { counts["exit_code"] = childExitCode }
      counts.merge(link.diagnostics()) { pane, _ in pane }
      if writes.droppedBytes > 0 { counts["dropped_input_bytes"] = writes.droppedBytes }
      return counts
    }
  }

  public func waitForFrame(timeout: TimeInterval,
                           where predicate: @Sendable (TerminalFrame) -> Bool) async -> TerminalFrame? {
    let deadline = Date().addingTimeInterval(timeout)
    while Date() < deadline {
      if let frame = currentFrame(), predicate(frame) { return frame }
      try? await Task.sleep(for: .milliseconds(50))
    }
    if let frame = currentFrame(), predicate(frame) { return frame }
    return nil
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
  public func simulateConnectionDrop() {
    dataSocket?.drop()
    link.dropControl()
  }

  /// Drops both connections and forgets the control reconnect token, as if the client had been
  /// away longer than the server keeps it: the link comes back as a new client and every pane
  /// starts its stream over with a new ticket and a fresh snapshot. For tests and diagnostics.
  public func simulateClientExpiry() {
    link.forgetReconnectToken()
    dataSocket?.drop()
    link.dropControl()
  }

  /// The newest `session.view` seen by the shared link.
  public func currentView() -> RexSessionView? {
    link.view
  }

  public func close() {
    connectTask?.cancel()
    pump?.cancel()
    dataSocket?.close()
    // Leave the session and block running; only give up the claim and this pane's count on the link.
    let release = releasePayload()
    let link = link
    Task { [weak self] in
      if let release { _ = try? await link.call("session.disown_block", release) }
      self?.releaseLink()
    }
    queue.async {
      self.closed = true
      self.screen = nil
      self.restartTask?.cancel()
      self.restartTask = nil
    }
  }
}

extension RexRemoteSession {
  /// The session's current control connection (replaced on reconnect).
  var control: RexControlClient? {
    link.control
  }

  var controlDown: Bool {
    link.isDown
  }

  /// Replaced on data RESUME.
  var dataSocket: RexWebSocket? {
    get { dataSocketBox.value }
    set { dataSocketBox.value = newValue }
  }

  /// Gives back this pane's count on the link, once.
  private func releaseLink() {
    let first = linkReleased.withLock { released -> Bool in
      defer { released = true }
      return !released
    }
    if first {
      if let token = subscription.value { link.unsubscribe(token) }
      link.release()
    }
  }

  /// A data stream opened with a new ticket, its snapshot restored, not yet live.
  struct OpenedStream: @unchecked Sendable {
    let screen: VTScreen
    let nonce: UInt64
    let bytes: RexByteQueue
    let consumedBytes: Int
    let pump: Task<Void, Never>
  }

  /// `data.connect` for this pane's block, HELLO, WELCOME, and the snapshot.
  func openStream() async throws -> OpenedStream {
    // The ticket is a one-time credential: it is never logged or stored.
    let ticket = try await link.call("data.connect", .object([
      "session_id": .string(sessionID),
      "block_id": .string(blockID),
      "data_ref_id": .string("terminal"),
      "subprotocol": .string(RexAPI.dataSubprotocol)
    ]))
    guard let ticketText = ticket["ticket"]?.string else { throw RexError.protocolViolation("no data ticket") }
    let hello = try RexDataHandshake.hello(ticket: ticketText)

    let data = RexWebSocket(socketPath: socketPath, resource: "/api/data", subprotocol: RexAPI.dataSubprotocol)
    dataSocket = data
    let bytes = RexByteQueue()
    let handshake = RexOneShot<RexDataHandshake.Welcome>()
    var pump: Task<Void, Never>?
    do {
      try await data.connect()
      data.sendBinary(hello)
      pump = Task { [weak self] in
        await self?.runDataStream(first: data, bytes: bytes, handshake: handshake)
      }
      let welcome = try await handshake.value(timeout: 5)
      let restored = try await Self.restore(from: bytes)
      let screen = try VTScreen(adopting: restored.handle)
      guard let pump else { throw RexError.connectionClosed("data stream") }
      return OpenedStream(screen: screen, nonce: welcome.nonce, bytes: bytes,
                          consumedBytes: restored.consumedBytes, pump: pump)
    } catch {
      pump?.cancel()
      data.close()
      throw error
    }
  }

  /// Makes `opened` the pane's screen and stream. On `queue`.
  func install(_ opened: OpenedStream) {
    let screen = opened.screen
    screen.receive = { [weak self] event in self?.receive?(event) }
    screen.write = { [weak self] data in self?.forward(data) }
    if let size = requestedSize {
      screen.resize(columns: screen.columns, rows: screen.rowCount,
                    cellWidth: size.cellWidth, cellHeight: size.cellHeight)
    }
    if !appColors.isEmpty { screen.configureColors(mergedColors()) }
    self.screen = screen
    filter = RexStreamFilter(nonce: opened.nonce)
    maxMessageBytes = link.maxMessageBytes
    connectionGeneration += 1
    streamGeneration += 1
    pump = opened.pump
    let generation = streamGeneration
    opened.bytes.goLive(consumed: opened.consumedBytes, onData: { [weak self] chunk in
      guard let self else { return }
      queue.async {
        guard generation == self.streamGeneration else { return }
        self.ingest(chunk)
      }
    }, onClose: { [weak self] error in
      guard let self else { return }
      queue.async { self.connectionEnded(error, generation: generation) }
    })
    schedulePublish()
  }

  private static func restore(from bytes: RexByteQueue) async throws -> RestoredTerminal {
    try await withCheckedThrowingContinuation { continuation in
      DispatchQueue.global(qos: .userInitiated).async {
        continuation.resume(with: Result { try RexSnapshot.restore(from: bytes) })
      }
    }
  }

  // MARK: - Queue-confined stream handling

  private func ingest(_ data: Data) {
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
    queue.asyncAfter(deadline: .now() + .milliseconds(8)) {
      self.framePending = false
      guard !self.closed, let screen = self.screen else { return }
      screen.updateSearch()
      self.receive?(.frame(screen.frame()))
    }
  }

  /// The stream ended and could not be resumed: start over with a new ticket when that can help.
  private func connectionEnded(_ error: Error?, generation: Int) {
    guard !closed, generation == streamGeneration else { return }
    guard RexDataStreamState.canRestart(after: error), link.isUsable, link.view?.block(blockID) != nil else {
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
