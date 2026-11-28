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
  public func start(receive: @escaping @Sendable (SessionEvent) -> Void) throws {
    queue.sync { self.receive = receive }
    let task = Task { [weak self] in
      guard let self else { return }
      do {
        _ = try await connect(receive: receive)
        if queue.sync(execute: { closed }) {
          close()
          return
        }
        await claimOwnership()
      } catch {
        queue.async { self.showFailure(error) }
      }
    }
    queue.sync { connectTask = task }
  }

  public func send(_ data: Data) {
    queue.async { self.enqueueWrite(data) }
  }

  public func key(_ input: TerminalKeyInput) {
    mutateInput { $0.key(input) }
  }

  public func configureColors(_ values: [String: String]) {
    queue.async {
      self.appColors = values
      if self.placeholderDetail != nil { self.renderPlaceholder() }
      self.screen?.configureColors(self.mergedColors())
      self.schedulePublish()
    }
  }

  public func paste(_ text: String) {
    mutateInput { $0.paste(text) }
  }

  public func resize(columns: Int, rows: Int, cellWidth: Int, cellHeight: Int) {
    queue.async {
      let size = RexGridSize(columns: max(1, columns), rows: max(1, rows),
                             cellWidth: max(1, cellWidth), cellHeight: max(1, cellHeight))
      self.requestedSize = size
      if self.placeholderDetail != nil {
        self.renderPlaceholder()
        return
      }
      // The grid follows the block's owner (rex1 resize); only the local cell size changes here,
      // so pixel-based selection and mouse math match this view.
      if let screen = self.screen {
        screen.resize(columns: screen.columns, rows: screen.rowCount,
                      cellWidth: size.cellWidth, cellHeight: size.cellHeight)
      }
      self.scheduleResize()
    }
  }

  public func scroll(delta: Int) {
    mutate { $0.scroll(tag: GHOSTTY_TERMINAL_SCROLL_VIEWPORT_DELTA, value: delta) }
  }

  public func scroll(toRow row: Int) {
    mutate { $0.scroll(tag: GHOSTTY_TERMINAL_SCROLL_VIEWPORT_ROW, value: row) }
  }

  public func select(_ input: TerminalSelectionInput) {
    mutate { $0.select(input) }
  }

  public func selectAll() {
    mutate { $0.selectAll() }
  }

  public func copySelection() {
    mutate { $0.copySelection() }
  }

  public func search(_ query: String?) {
    mutate { $0.search(query) }
  }

  public func navigateSearch(forward: Bool) {
    mutate { $0.navigateSearch(forward: forward) }
  }

  public func mouse(x: Double, y: Double, button: UInt32, action: UInt32, modifiers: UInt16) {
    mutateInput { $0.mouse(x: x, y: y, button: button, action: action, modifiers: modifiers) }
  }

  public func focus(_ focused: Bool) {
    mutateInput { $0.focus(focused) }
  }
}

// MARK: - Queue-confined helpers

extension RexRemoteSession {
  func mergedColors() -> [String: String] {
    remoteTheme.merging(appColors) { _, app in app }
  }

  func mutate(_ action: @escaping @Sendable (VTScreen) -> Void) {
    queue.async {
      guard !self.closed, let screen = self.screen else { return }
      action(screen)
      self.schedulePublish()
    }
  }

  /// Runs an encoder on the mirror and forwards what it writes.
  func mutateInput(_ action: @escaping @Sendable (VTScreen) -> Void) {
    mutate { screen in
      self.forwardingInput = true
      action(screen)
      self.forwardingInput = false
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
    guard !closed, !controlDown, let control, !sessionID.isEmpty,
          let text = writes.next(maxMessageBytes: maxMessageBytes) else { return }
    let payload = JSONValue.object([
      "session_id": .string(sessionID),
      "block_id": .string(blockID),
      "args": .object(["data": .string(text)])
    ])
    let generation = connectionGeneration
    Task { [weak self] in
      let failure: Error?
      do {
        _ = try await control.call("com.superlogical.terminal.write", payload)
        failure = nil
      } catch {
        failure = error
      }
      guard let self else { return }
      queue.async { self.writeFinished(generation: generation, failure: failure) }
    }
  }

  private func writeFinished(generation: Int, failure: Error?) {
    // A write from an older connection was already abandoned on reconnect.
    guard generation == connectionGeneration else { return }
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
    queue.asyncAfter(deadline: .now() + .milliseconds(40)) { self.sendResize() }
  }

  private func sendResize() {
    resizeScheduled = false
    guard !closed, let control, let size = requestedSize, size != sentSize else { return }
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
        guard let self else { return }
        queue.async {
          self.sentSize = nil
          self.receive?(.error("Rex resize: \(error)"))
        }
      }
    }
  }

  func claimOwnership() async {
    guard ownership != .observe, let control else { return }
    let payload = JSONValue.object([
      "session_id": .string(sessionID),
      "block_ids": .array([.string(blockID)]),
      "mode": .string(ownership.rawValue)
    ])
    do {
      let result = try await control.call("session.own_block", payload)
      let owner = result["blocks"]?.array?.first?["owner"]?.string
      let me = link.clientID
      queue.async {
        self.messageCounts[owner != nil && owner == me ? "owner" : "owner_queued", default: 0] += 1
        self.sentSize = nil
        self.scheduleResize()
      }
    } catch {
      queue.async { self.receive?(.error("Rex own_block: \(error)")) }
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

  /// Redraws the placeholder for the current size and colors. On `queue`.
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
  static func placeholderScreen(columns: Int, rows: Int, detail: String) -> VTScreen? {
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
  static func displayWidth(_ text: String) -> Int {
    text.unicodeScalars.reduce(0) { width, scalar in
      switch scalar.value {
      case 0x1100 ... 0x115F, 0x2E80 ... 0xA4CF, 0xAC00 ... 0xD7A3, 0xF900 ... 0xFAFF, 0xFE30 ... 0xFE4F,
           0xFF00 ... 0xFF60, 0xFFE0 ... 0xFFE6: width + 2
      default: width + 1
      }
    }
  }
}
