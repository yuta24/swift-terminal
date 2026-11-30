import AppKit
import TerminalSession

/// Which parts of the view a new frame needs redrawn.
extension TerminalView {
  /// Makes `frame` current and returns the rects to redraw, or nil to redraw the whole view.
  func applyFrame(_ frame: TerminalFrame) -> [NSRect]? {
    let old = terminalFrame
    terminalFrame = frame
    // Marked text follows the cursor and may span several cells: redraw all while composing.
    guard !hasMarkedText(), let old, let rows = Self.changedRows(from: old, to: frame) else { return nil }
    var rects: [NSRect] = []
    var index = 0
    while index < rows.count {
      // One rect per run of adjacent changed rows, across the full width.
      var end = index + 1
      while end < rows.count, rows[end] == rows[end - 1] + 1 {
        end += 1
      }
      rects.append(NSRect(x: 0, y: CGFloat(rows[index]) * cellSize.height,
                          width: bounds.width, height: CGFloat(end - index) * cellSize.height))
      index = end
    }
    if old.cursorColumn != frame.cursorColumn || old.cursorRow != frame.cursorRow ||
      old.cursorVisible != frame.cursorVisible || old.cursorStyle != frame.cursorStyle ||
      old.cursorColor != frame.cursorColor || old.cursorBlinking != frame.cursorBlinking {
      rects.append(cellRect(column: old.cursorColumn, row: old.cursorRow))
      rects.append(cursorRect)
    }
    return rects
  }

  /// The rows of `new` that differ from `old`, or nil when everything must be redrawn: no
  /// earlier frame, another size or background, or another scroll position.
  static func changedRows(from old: TerminalFrame?, to new: TerminalFrame) -> [Int]? {
    guard let old, old.columns == new.columns, old.rows.count == new.rows.count,
          old.background == new.background, old.scrollOffset == new.scrollOffset else { return nil }
    return new.rows.indices.filter { old.rows[$0] != new.rows[$0] }
  }

  /// The cursor is filled in a key window and outlined otherwise: redraw its cell when this
  /// view's window gains or loses key status. Every window is watched and the current one picked
  /// in the handler, so moving the view to another window needs no new observer. Selector-based,
  /// so it goes away with the view.
  func observeKeyWindowChanges() {
    for name in [NSWindow.didBecomeKeyNotification, NSWindow.didResignKeyNotification] {
      NotificationCenter.default.addObserver(self, selector: #selector(cursorWindowKeyChanged(_:)),
                                             name: name, object: nil)
    }
  }

  @objc func cursorWindowKeyChanged(_ notification: Notification) {
    guard let window, notification.object as? NSWindow === window else { return }
    setNeedsDisplay(cursorRect)
    if notification.name == NSWindow.didBecomeKeyNotification, wantsFocus, tabVisible, window.firstResponder === self {
      onGainKeyFocus?()
    }
  }

  func cellRect(column: Int, row: Int) -> NSRect {
    NSRect(x: CGFloat(column) * cellSize.width, y: CGFloat(row) * cellSize.height,
           width: cellSize.width, height: cellSize.height)
  }
}
