import Foundation
import GhosttyVt

/// How a `RexRemoteSession` claims its block. The block's terminal size follows its owner.
public enum RexOwnership: String, Sendable {
  /// Never claim; never send a size (read-only viewers, tests on user sessions).
  case observe
  /// `session.own_block` mode `request`: owner now only if nobody is, else in line.
  case request
  /// `session.own_block` mode `take`: owner right away.
  case take
}

struct RexGridSize: Equatable {
  var columns: Int
  var rows: Int
  var cellWidth: Int
  var cellHeight: Int
}

/// `TerminalSessionProtocol` for a Rex pane. The local `VTScreen` mirrors the server's terminal:
/// scrollback, selection, copy and search run locally; keys, paste, mouse and focus are encoded
/// by the mirror (it has the same modes) and the bytes go to `com.superlogical.terminal.write`.
/// Replies the mirror would send to the PTY (DSR, DA, ...) are dropped: the server's terminal
/// answers those itself.
extension RexRemoteSession: TerminalSessionProtocol {
  /// Connects in the background (once per pane, like `connect`); a failure shows in the pane.
  nonisolated public func start(receive: @escaping @Sendable (SessionEvent) -> Void,
                                clipboard: SessionClipboard) throws {
    // Never waits: a second start is refused on the actor, and only the first one's clipboard
    // handler is installed (before the stream opens, so before any request can come).
    enqueue { session in
      do {
        try session.beginConnect(receive: receive)
      } catch {
        if !session.closed { receive(.error("Rex: \(error)")) }
        return
      }
      session.clipboard.configure(clipboard)
      session.connectTask = Task { await session.runStart() }
    }
  }

  nonisolated public func send(_ data: Data) {
    enqueue { $0.enqueueWrite(data) }
  }

  nonisolated public func key(_ input: TerminalKeyInput) {
    mutateInput { $0.key(input) }
  }

  nonisolated public func configureColors(_ values: [String: String]) {
    enqueue { session in
      session.appColors = values
      if session.placeholderDetail != nil { session.renderPlaceholder() }
      session.screen?.configureColors(session.mergedColors())
      session.schedulePublish()
    }
  }

  nonisolated public func configureClipboard(_ settings: ClipboardSettings) {
    clipboard.configure(settings)
  }

  nonisolated public func paste(_ text: String) {
    mutateInput { $0.paste(text) }
  }

  nonisolated public func resize(columns: Int, rows: Int, cellWidth: Int, cellHeight: Int) {
    enqueue { session in
      let size = RexGridSize(columns: max(1, columns), rows: max(1, rows),
                             cellWidth: max(1, cellWidth), cellHeight: max(1, cellHeight))
      session.requestedSize = size
      if session.placeholderDetail != nil {
        session.renderPlaceholder()
        return
      }
      // The grid follows the block's owner (rex1 resize); only the local cell size changes here,
      // so pixel-based selection and mouse math match this view.
      if let screen = session.screen {
        screen.resize(columns: screen.columns, rows: screen.rowCount,
                      cellWidth: size.cellWidth, cellHeight: size.cellHeight)
      }
      session.scheduleResize()
    }
  }

  nonisolated public func scroll(delta: Int) {
    mutate { $0.scroll(tag: GHOSTTY_TERMINAL_SCROLL_VIEWPORT_DELTA, value: delta) }
  }

  nonisolated public func scroll(toRow row: Int) {
    mutate { $0.scroll(tag: GHOSTTY_TERMINAL_SCROLL_VIEWPORT_ROW, value: row) }
  }

  nonisolated public func select(_ input: TerminalSelectionInput) {
    mutate { $0.select(input) }
  }

  nonisolated public func selectAll() {
    mutate { $0.selectAll() }
  }

  nonisolated public func copySelection() {
    mutate { $0.copySelection() }
  }

  nonisolated public func search(_ query: String?) {
    mutate { $0.search(query) }
  }

  nonisolated public func navigateSearch(forward: Bool) {
    mutate { $0.navigateSearch(forward: forward) }
  }

  nonisolated public func mouse(x: Double, y: Double, button: UInt32, action: UInt32, modifiers: UInt16) {
    mutateInput { $0.mouse(x: x, y: y, button: button, action: action, modifiers: modifiers) }
  }

  nonisolated public func focus(_ focused: Bool) {
    mutateInput { $0.focus(focused) }
  }
}

// MARK: - Actor helpers

extension RexRemoteSession {
  /// `start`'s connect, then the claim. On the actor.
  private func runStart() async {
    do {
      _ = try await attach()
    } catch {
      // Closed while connecting: nothing to show, whatever the error.
      guard !closed else { return }
      // Closed now, before anything queued later; the failure is shown after what is already
      // queued (a resize there sizes the failure screen).
      finishClose()
      enqueue { $0.showFailure(error) }
      return
    }
    if reserveClaim() { startClaims(testable: false) }
  }

  func mergedColors() -> [String: String] {
    remoteTheme.merging(appColors) { _, app in app }
  }

  nonisolated func mutate(_ action: @escaping @Sendable (VTScreen) -> Void) {
    enqueue { session in
      guard !session.closed, let screen = session.screen else { return }
      action(screen)
      session.schedulePublish()
    }
  }

  /// Runs an encoder on the mirror and forwards what it writes.
  nonisolated func mutateInput(_ action: @escaping @Sendable (VTScreen) -> Void) {
    enqueue { session in
      guard !session.closed, let screen = session.screen else { return }
      session.forwardingInput = true
      action(screen)
      session.forwardingInput = false
      session.schedulePublish()
    }
  }

  /// `VTScreen.write`: encoder output while `forwardingInput`, otherwise a terminal reply.
  func forward(_ data: Data) {
    guard forwardingInput else {
      messageCounts["dropped_reply", default: 0] += 1
      return
    }
    enqueueWrite(data)
  }

  func enqueueWrite(_ data: Data) {
    guard !closed, !data.isEmpty else { return }
    writes.enqueue(data)
    pumpWrites()
  }

  func pumpWrites() {
    guard !closed, let current = link.currentControl, !sessionID.isEmpty,
          let text = writes.next(maxMessageBytes: maxMessageBytes, control: current.generation) else { return }
    let payload = JSONValue.object([
      "session_id": .string(sessionID),
      "block_id": .string(blockID),
      "args": .object(["data": .string(text)])
    ])
    let control = current.control
    let write = writes.inFlightID
    Task { [weak self] in
      let failure: Error?
      do {
        _ = try await control.call("com.superlogical.terminal.write", payload)
        failure = nil
      } catch {
        failure = error
      }
      self?.enqueue { $0.writeFinished(write, failure: failure) }
    }
  }

  private func writeFinished(_ write: Int?, failure: Error?) {
    // Only the answer to the write in flight itself: one that was abandoned with its connection
    // changes nothing, whatever is in flight now.
    guard let write, writes.inFlightID == write else { return }
    if let failure {
      if case RexError.notSent = failure {
        // Never left this machine: send it after the reconnect.
        writes.retryInFlight()
        return
      }
      if case RexError.connectionClosed = failure {
        // Lost with the connection: it may have reached the terminal, so it is not resent.
        writes.abandonInFlight()
        messageCounts["abandoned_write", default: 0] += 1
        return
      }
      receive?(.error("Rex write: \(failure)"))
    }
    writes.completed()
    pumpWrites()
  }

  func scheduleResize() {
    guard ownership != .observe, screen != nil, !resizeScheduled, !closed else { return }
    resizeScheduled = true
    enqueue(after: .milliseconds(40)) { $0.sendResize() }
  }

  private func sendResize() {
    resizeScheduled = false
    guard !closed, let current = link.currentControl, let size = requestedSize,
          size != sentSize else { return }
    let control = current.control
    let generation = current.generation
    sentSize = size
    let payload = JSONValue.object([
      "session_id": .string(sessionID),
      "block_id": .string(blockID),
      "args": .object([
        "columns": .int(size.columns),
        "rows": .int(size.rows),
        "cell_width_px": .int(min(size.cellWidth, 65535)),
        "cell_height_px": .int(min(size.cellHeight, 65535))
      ])
    ])
    Task { [weak self] in
      do {
        _ = try await control.call("com.superlogical.terminal.resize", payload)
      } catch {
        self?.enqueue { session in
          // No answer from the current connection (an older one, lost, or after close) changes
          // nothing; the reconnect sends the size again. A protocol violation is shown all the same.
          guard session.isCurrent(failure: error, controlGeneration: generation) else {
            if session.isShownViolation(error) { session.receive?(.error("Rex resize: \(error)")) }
            return
          }
          session.sentSize = nil
          session.receive?(.error("Rex resize: \(error)"))
        }
      }
    }
  }

  /// Marks the claim pending and reserves it, synchronously on the actor: one `own_block` at a
  /// time per pane. True when the caller must now run it (`runClaims`). While one runs, it only
  /// marks it, and the running claim sends once more on the control connection current then,
  /// unless its answer was taken.
  func reserveClaim() -> Bool {
    guard !closed, ownership != .observe else { return false }
    claimPending = true
    guard !claimRunning else {
      claimAgain = true
      return false
    }
    claimRunning = true
    return true
  }

  /// Runs the claim `reserveClaim` reserved in a new task, kept as `claimTask`. `testable`: a
  /// reconnect's claim, which `claimTaskForTesting` starts instead when set (`claimTask` then ends
  /// when its `run` does).
  func startClaims(testable: Bool) {
    let run: @Sendable () async -> Void = { [weak self] in await self?.runClaims() }
    guard testable, let start = claimTaskForTesting else {
      claimTask = Task { await run() }
      return
    }
    let (ended, end) = AsyncStream<Void>.makeStream()
    start {
      await run()
      end.finish()
    }
    claimTask = Task {
      for await _ in ended {}
    }
  }

  /// Runs the claim `reserveClaim` reserved. Sends nothing once an answer was taken (or the pane
  /// closed), even if it starts late.
  func runClaims() async {
    while claimPending, !closed {
      claimAgain = false
      await sendClaim()
      guard claimAgain else { break }
    }
    claimRunning = false
  }

  /// One `own_block` on the current control connection. Its answer clears `claimPending`.
  private func sendClaim() async {
    // No control connection now: the reconnect asks again.
    guard !closed, let current = link.currentControl else { return }
    let payload = JSONValue.object([
      "session_id": .string(sessionID),
      "block_ids": .array([.string(blockID)]),
      "mode": .string(ownership.rawValue)
    ])
    do {
      let result = try await current.control.call("session.own_block", payload)
      // An answer from an older control connection, or after close, changes nothing.
      guard isCurrent(controlGeneration: current.generation) else { return }
      claimPending = false
      let owner = result["blocks"]?.array?.first?["owner"]?.string
      // The client this request went as.
      let me = current.clientID
      messageCounts[owner != nil && owner == me ? "owner" : "owner_queued", default: 0] += 1
      sentSize = nil
      scheduleResize()
    } catch {
      // Not an answer from the current connection: still pending, asked again after the reconnect.
      // A protocol violation is shown all the same (its cause would show nowhere else).
      guard isCurrent(failure: error, controlGeneration: current.generation) else {
        if isShownViolation(error) { receive?(.error("Rex own_block: \(error)")) }
        return
      }
      claimPending = false
      receive?(.error("Rex own_block: \(error)"))
    }
  }

  /// `session.disown_block` payload when this session claimed its block.
  func releasePayload() -> JSONValue? {
    guard ownership != .observe, !sessionID.isEmpty, !blockID.isEmpty else { return nil }
    return .object(["session_id": .string(sessionID), "block_ids": .array([.string(blockID)])])
  }

  /// Shows a connect failure in the pane instead of leaving it blank. A block that is not a
  /// terminal gets a quiet placeholder instead of an error.
  func showFailure(_ error: Error) {
    if case let RexError.notTerminal(_, flavor) = error {
      placeholderDetail = flavor ?? ""
      renderPlaceholder()
      return
    }
    let size = requestedSize
    guard let screen = try? VTScreen(columns: size?.columns ?? 80, rows: size?.rows ?? 24) else { return }
    screen.feed(Data("\r\n  Rex: could not attach (\(error))\r\n".utf8))
    receive?(.frame(screen.frame()))
    receive?(.error("Rex: \(error)"))
  }

  static let placeholderMessage = "このペインは表示できません"

  /// Redraws the placeholder for the current size and colors.
  func renderPlaceholder() {
    guard let detail = placeholderDetail else { return }
    let size = requestedSize
    guard let screen = Self.placeholderScreen(columns: size?.columns ?? 80, rows: size?.rows ?? 24,
                                              detail: detail) else { return }
    if let size {
      screen.resize(columns: screen.columns, rows: screen.rowCount,
                    cellWidth: size.cellWidth, cellHeight: size.cellHeight)
    }
    if !appColors.isEmpty { screen.configureColors(mergedColors()) }
    receive?(.frame(screen.frame()))
  }

  /// A screen with the message centered, the detail (dim) under it, and no cursor.
  nonisolated static func placeholderScreen(columns: Int, rows: Int, detail: String) -> VTScreen? {
    guard let screen = try? VTScreen(columns: max(1, columns), rows: max(1, rows)) else { return nil }
    let lines = [(placeholderMessage, false)] + (detail.isEmpty ? [] : [(detail, true)])
    var text = "\u{1b}[?25l"
    let top = max(0, (rows - lines.count) / 2)
    for (index, (line, dim)) in lines.enumerated() {
      let column = max(0, (columns - displayWidth(line)) / 2)
      text += "\u{1b}[\(top + index + 1);\(column + 1)H" + (dim ? "\u{1b}[2m" : "") + line + "\u{1b}[0m"
    }
    screen.feed(Data(text.utf8))
    return screen
  }

  /// Terminal cells for `text`: 2 for East Asian wide characters, 1 otherwise. Enough to center
  /// the placeholder.
  nonisolated static func displayWidth(_ text: String) -> Int {
    text.unicodeScalars.reduce(0) { width, scalar in
      switch scalar.value {
      case 0x1100 ... 0x115F, 0x2E80 ... 0xA4CF, 0xAC00 ... 0xD7A3, 0xF900 ... 0xFAFF, 0xFE30 ... 0xFE4F,
           0xFF00 ... 0xFF60, 0xFFE0 ... 0xFFE6: width + 2
      default: width + 1
      }
    }
  }
}
