import Foundation
import GhosttyVt

extension HerdrCoreSession: TerminalSessionProtocol {
  nonisolated public func start(receive: @escaping @Sendable (SessionEvent) -> Void,
                                clipboard: SessionClipboard) throws {
    enqueue { pane in
      guard !pane.closed, pane.receive == nil else { return }
      pane.receive = receive
      pane.clipboard.configure(clipboard)
      pane.begin()
    }
  }

  nonisolated public func close() {
    clipboard.close()
    enqueue { pane in
      pane.closed = true
      pane.releaseAttempt()
      pane.receive = nil
      pane.screen = nil
    }
  }

  nonisolated public func send(_ data: Data) {
    enqueue { if $0.ready { $0.sendInput(.data, data) } }
  }

  nonisolated public func key(_ input: TerminalKeyInput) {
    mutate(input: true) { $0.key(input) }
  }

  nonisolated public func paste(_ text: String) {
    mutate(input: true) { $0.paste(text) }
  }

  nonisolated public func configureColors(_ values: [String: String]) {
    enqueue { pane in
      pane.colors = values
      pane.screen?.configureColors(values)
      pane.schedulePublish()
    }
  }

  nonisolated public func configureClipboard(_ settings: ClipboardSettings) {
    clipboard.configure(settings)
  }

  nonisolated public func focus(_ focused: Bool) {
    enqueue { pane in
      guard pane.focused != focused else { return }
      pane.focused = focused
      if focused { pane.sendSize() }
      pane.sendInput(.focus, Data([focused ? 1 : 0]))
    }
  }

  nonisolated public func resize(columns: Int, rows: Int, cellWidth: Int, cellHeight: Int) {
    enqueue { pane in
      guard !pane.closed else { return }
      let size = TerminalGridSize(columns: max(1, columns), rows: max(1, rows),
                                  cellWidth: max(1, cellWidth), cellHeight: max(1, cellHeight))
      guard pane.desired != size else { return }
      pane.desired = size
      guard pane.receive != nil, pane.acceptGrid(columns: size.columns, rows: size.rows) else { return }
      if let screen = pane.screen {
        screen.resize(
          columns: screen.columns,
          rows: screen.rowCount,
          cellWidth: size.cellWidth,
          cellHeight: size.cellHeight, gridLimit: Self.gridLimit
        )
      }
      pane.sendSize()
    }
  }

  nonisolated private func mutate(input: Bool = false, _ action: @escaping @Sendable (VTScreen) -> Void) {
    enqueue { pane in
      guard !pane.closed, let screen = pane.screen, !input || pane.ready else { return }
      pane.forwardingInput = input
      action(screen)
      pane.forwardingInput = false
      pane.schedulePublish()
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
    mutate(input: true) { $0.mouse(x: x, y: y, button: button, action: action, modifiers: modifiers) }
  }
}
