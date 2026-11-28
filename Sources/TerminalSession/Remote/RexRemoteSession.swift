import Foundation
import GhosttyVt

public struct RexTarget: Sendable {
  public var sessionID: String?
  public var sessionLabel: String?
  public var blockID: String?

  public init(sessionID: String? = nil, sessionLabel: String? = nil, blockID: String? = nil) {
    self.sessionID = sessionID
    self.sessionLabel = sessionLabel
    self.blockID = blockID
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

/// One pane of a Rex session shown in a local Ghostty terminal: control connection for
/// attach/keys, data connection for the snapshot and live PTY bytes.
///
/// Conforms to `TerminalSessionProtocol` in `RexRemoteSession+Terminal.swift`; control events
/// keep `view` current in `RexRemoteSession+Events.swift`. The mirror's `write` hook forwards only
/// encoder output: the server's own terminal already answers queries (DSR, DA, ...).
public final class RexRemoteSession: @unchecked Sendable {
  let socketPath: String
  private let target: RexTarget
  let clientName: String
  let queue = DispatchQueue(label: "swift-terminal.rex.session")
  // Confined to `queue`.
  var screen: VTScreen?
  private var filter: RexStreamFilter?
  var receive: (@Sendable (SessionEvent) -> Void)?
  private var framePending = false
  var closed = false
  var messageCounts = [String: Int]()
  private var childExitCode: Int?
  var view: RexSessionView?
  var viewRefresh = RexViewRefreshState()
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
  // Written once during `connect`.
  private let controlBox = RexLocked<RexControlClient?>(nil)
  private let dataSocketBox = RexLocked<RexWebSocket?>(nil)
  var pump: Task<Void, Never>?
  /// Newest control reconnect token (queue-confined). A credential: never log it.
  var reconnectToken: String?
  /// The control connection dropped and a reconnect is running (queue-confined).
  var controlDown = false

  /// Replaced on reconnect.
  var control: RexControlClient? {
    get { controlBox.value }
    set { controlBox.value = newValue }
  }

  /// Replaced on data RESUME.
  var dataSocket: RexWebSocket? {
    get { dataSocketBox.value }
    set { dataSocketBox.value = newValue }
  }

  var eventTask: Task<Void, Never>?
  var sessionID = ""
  var blockID = ""

  public init(socketPath: String = RexAPI.defaultSocketPath, target: RexTarget = RexTarget(),
              clientName: String = "swift-terminal", ownership: RexOwnership = .observe) {
    self.socketPath = socketPath
    self.ownership = ownership
    self.target = target
    self.clientName = clientName
  }

  deinit {
    pump?.cancel()
    eventTask?.cancel()
  }

  // swiftlint:disable:next function_body_length
  public func connect(receive: @escaping @Sendable (SessionEvent) -> Void = { _ in }) async throws -> RexAttachment {
    queue.sync { self.receive = receive }
    var info = RexControlClient.ClientInfo()
    info.name = clientName
    let control = try await RexControlClient.connect(socketPath: socketPath, client: info)
    self.control = control
    let token = await control.welcome?.reconnectToken
    queue.sync { reconnectToken = token }
    do {
      let sessionID = try await resolveSession(control)
      let attach = try await control.call("session.attach", .object(["session_id": .string(sessionID)]))
      guard let viewJSON = attach["view"] else { throw RexError.protocolViolation("session.attach without a view") }
      let view = RexSessionView(json: viewJSON)
      guard let block = view.preferredTerminalBlock(id: target.blockID) else {
        throw RexError.notFound("terminal block in session \(sessionID)")
      }
      self.sessionID = sessionID
      blockID = block.blockID

      // The ticket is a one-time credential: it is never logged or stored.
      let ticket = try await control.call("data.connect", .object([
        "session_id": .string(sessionID),
        "block_id": .string(block.blockID),
        "data_ref_id": .string("terminal"),
        "subprotocol": .string(RexAPI.dataSubprotocol)
      ]))
      guard let ticketText = ticket["ticket"]?.string else { throw RexError.protocolViolation("no data ticket") }
      let hello = try RexDataHandshake.hello(ticket: ticketText)

      let data = RexWebSocket(socketPath: socketPath, resource: "/api/data", subprotocol: RexAPI.dataSubprotocol)
      dataSocket = data
      try await data.connect()
      data.sendBinary(hello)

      let bytes = RexByteQueue()
      let handshake = RexOneShot<RexDataHandshake.Welcome>()
      pump = Task { [weak self] in
        await self?.runDataStream(first: data, bytes: bytes, handshake: handshake)
      }
      let welcome = try await handshake.value(timeout: 5)

      let restored = try await Self.restore(from: bytes)
      let screen = try VTScreen(adopting: restored.handle)
      let attachment = await RexAttachment(
        sessionID: sessionID,
        sessionLabel: view.label ?? "",
        blockID: block.blockID,
        blockLabel: block.label,
        columns: screen.columns,
        rows: screen.rowCount,
        apiRevision: control.welcome?.apiRevision ?? 0
      )
      let maxBytes = await control.welcome?.maxMessageBytes ?? 65536
      queue.sync {
        screen.receive = { [weak self] event in self?.receive?(event) }
        screen.write = { [weak self] data in self?.forward(data) }
        if let size = self.requestedSize {
          screen.resize(columns: screen.columns, rows: screen.rowCount,
                        cellWidth: size.cellWidth, cellHeight: size.cellHeight)
        }
        if !self.appColors.isEmpty { screen.configureColors(self.mergedColors()) }
        self.screen = screen
        self.filter = RexStreamFilter(nonce: welcome.nonce)
        self.view = view
        self.maxMessageBytes = maxBytes
        self.connectionGeneration += 1
      }
      startEvents(control)
      bytes.goLive(consumed: restored.consumedBytes, onData: { [weak self] chunk in
        guard let self else { return }
        queue.async { self.ingest(chunk) }
      }, onClose: { [weak self] error in
        guard let self else { return }
        queue.async { self.connectionEnded(error) }
      })
      queue.async { self.schedulePublish() }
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
    control?.dropConnection()
  }

  public func close() {
    connectTask?.cancel()
    pump?.cancel()
    eventTask?.cancel()
    dataSocket?.close()
    if let control {
      // Leave the session and block running; only give up the claim and the connection.
      let release = releasePayload()
      Task {
        if let release { _ = try? await control.call("session.disown_block", release) }
        await control.close()
      }
    }
    queue.async {
      self.closed = true
      self.screen = nil
    }
  }
}

extension RexRemoteSession {
  private static func restore(from bytes: RexByteQueue) async throws -> RestoredTerminal {
    try await withCheckedThrowingContinuation { continuation in
      DispatchQueue.global(qos: .userInitiated).async {
        continuation.resume(with: Result { try RexSnapshot.restore(from: bytes) })
      }
    }
  }

  // MARK: - Session discovery

  private func resolveSession(_ control: RexControlClient) async throws -> String {
    if let id = target.sessionID { return id }
    let list = try await control.call("session.list")
    let sessions = list["sessions"]?.array ?? []
    let match = sessions.first { session in
      guard let label = target.sessionLabel else { return true }
      return session["label"]?.string == label || session["session_id"]?.string?.hasSuffix(label) == true
    }
    guard let id = match?["session_id"]?.string else {
      throw RexError.notFound(target.sessionLabel.map { "session \($0)" } ?? "any session")
    }
    return id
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

  private func connectionEnded(_ error: Error?) {
    guard !closed else { return }
    receive?(.error(error.map { "\($0)" } ?? "Rex data connection closed"))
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
