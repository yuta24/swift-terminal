import AppKit
@testable import Terminal
@testable import TerminalSession
import Testing

/// Redrawing only what a new frame changed must give the same pixels as redrawing everything.
@Suite("Partial redraw")
@MainActor struct PartialRedrawTests {
  private static let columns = 30
  private static let rows = 8

  /// Inverse text, coloured backgrounds, wide graphemes, underline and a cursor.
  private func baseFrame() throws -> TerminalFrame {
    let screen = try VTScreen(columns: Self.columns, rows: Self.rows)
    screen.configureColors(["background": "#102030", "foreground": "#e0e0e0"])
    let lines: [String] = [
      "plain \u{1b}[7minverse\u{1b}[0m \u{1b}[41mred bg\u{1b}[0m end",
      "日本語 wide あ\u{1b}[44m漢字\u{1b}[0m x",
      "\u{1b}[4munder\u{1b}[0m \u{1b}[1mbold\u{1b}[0m \u{1b}[42;30mgreen\u{1b}[0m",
      "row three",
      "\u{1b}[43m                    \u{1b}[0m",
      "last line 🙂 e\u{301}"
    ]
    screen.feed(Data(lines.joined(separator: "\r\n").utf8))
    return screen.frame()
  }

  private func makeView(_ frame: TerminalFrame) -> TerminalView {
    let view = TerminalView(frame: .zero)
    view.setFrameSize(NSSize(width: view.cellSize.width * CGFloat(Self.columns) + 5,
                             height: view.cellSize.height * CGFloat(Self.rows) + 3))
    view.terminalFrame = frame
    return view
  }

  /// Draws `old` fully, then only the rects `new` needs, and compares with drawing `new` fully.
  private func expectSamePixels(from old: TerminalFrame, to new: TerminalFrame,
                                scale: CGFloat) throws -> [NSRect] {
    let view = makeView(old)
    defer { view.teardown() }
    let partial = try RenderHarness(size: view.bounds.size, scale: scale)
    partial.draw(view, rects: [view.bounds])
    let rects = try #require(view.applyFrame(new), "expected a partial redraw")
    partial.draw(view, rects: rects)

    let full = try RenderHarness(size: view.bounds.size, scale: scale)
    full.draw(view, rects: [view.bounds])
    let before = try RenderHarness(size: view.bounds.size, scale: scale)
    view.terminalFrame = old
    before.draw(view, rects: [view.bounds])
    #expect(before.pixels != full.pixels, "the two frames must look different")
    #expect(partial.pixels == full.pixels, "partial redraw differs at scale \(scale)")
    return rects
  }

  @Test(arguments: [1.0, 2.0])
  func changedCellsMatchFullRedraw(scale: CGFloat) throws {
    let old = try baseFrame()
    var new = old
    // Row 0: text and inverse change.
    new.rows[0][0].text = "P"
    new.rows[0][7].flags ^= 16
    // Row 1: a selection over a wide grapheme and its spacer, and a new background.
    for x in 0 ..< 4 {
      new.rows[1][x].selected = true
    }
    new.rows[1][10].background = TerminalColor(200, 100, 0)
    // Row 4: part of the yellow run takes the view's background.
    for x in 5 ..< 10 {
      new.rows[4][x].background = new.background
    }
    // The cursor moves from the end of the last row to row 6, which is otherwise unchanged.
    new.cursorRow = 6
    new.cursorColumn = 3
    let rects = try expectSamePixels(from: old, to: new, scale: scale)
    let view = makeView(old)
    defer { view.teardown() }
    let cell = view.cellSize
    // Rows 0-1 as one rect, row 4, then the old and the new cursor cells.
    #expect(rects == [
      NSRect(x: 0, y: 0, width: view.bounds.width, height: cell.height * 2),
      NSRect(x: 0, y: cell.height * 4, width: view.bounds.width, height: cell.height),
      view.cellRect(column: old.cursorColumn, row: old.cursorRow),
      view.cellRect(column: 3, row: 6)
    ])
  }

  @Test(arguments: [1.0, 2.0])
  func wideGraphemeChangeMatchesFullRedraw(scale: CGFloat) throws {
    let old = try baseFrame()
    var new = old
    // Swap the first wide grapheme for another; its spacer cell stays as is.
    new.rows[1][0].text = "漢"
    new.rows[1][2].text = "本"
    new.rows[1][2].selected = true
    new.rows[1][3].selected = true
    _ = try expectSamePixels(from: old, to: new, scale: scale)
  }

  @Test(arguments: [1.0, 2.0])
  func cursorOnlyChangeMatchesFullRedraw(scale: CGFloat) throws {
    let old = try baseFrame()
    var moved = old
    // Onto the spacer of a wide grapheme: the grapheme starts one column left of the cursor.
    moved.cursorRow = 1
    moved.cursorColumn = 1
    let rects = try expectSamePixels(from: old, to: moved, scale: scale)
    #expect(rects.count == 2)
    var hidden = moved
    hidden.cursorVisible = false
    _ = try expectSamePixels(from: moved, to: hidden, scale: scale)
  }

  @Test(arguments: [1.0, 2.0])
  func blinkRedrawsOnlyTheCursorCell(scale: CGFloat) throws {
    var frame = try baseFrame()
    frame.cursorBlinking = true
    frame.cursorRow = 1
    frame.cursorColumn = 2
    let view = makeView(frame)
    defer { view.teardown() }
    let partial = try RenderHarness(size: view.bounds.size, scale: scale)
    view.cursorPhase = true
    partial.draw(view, rects: [view.bounds])
    view.cursorPhase = false
    partial.draw(view, rects: [view.cursorRect])
    let full = try RenderHarness(size: view.bounds.size, scale: scale)
    full.draw(view, rects: [view.bounds])
    #expect(partial.pixels == full.pixels)
  }

  @Test func statusBadgeSurvivesARowRedraw() throws {
    let old = try baseFrame()
    var new = old
    new.rows[0][Self.columns - 1].text = "Z"
    let view = makeView(old)
    defer { view.teardown() }
    view.statusText = "reconnecting"
    let partial = try RenderHarness(size: view.bounds.size, scale: 2)
    partial.draw(view, rects: [view.bounds])
    let rects = try #require(view.applyFrame(new))
    partial.draw(view, rects: rects)
    let full = try RenderHarness(size: view.bounds.size, scale: 2)
    full.draw(view, rects: [view.bounds])
    #expect(partial.pixels == full.pixels)
  }

  @Test func unchangedFrameRedrawsNothing() throws {
    let frame = try baseFrame()
    let view = makeView(frame)
    defer { view.teardown() }
    #expect(view.applyFrame(frame)?.isEmpty == true)
  }

  @Test func redrawsEverythingWhenTheLayoutChanges() throws {
    let frame = try baseFrame()
    #expect(TerminalView.changedRows(from: nil, to: frame) == nil)
    var scrolled = frame
    scrolled.scrollOffset += 1
    #expect(TerminalView.changedRows(from: frame, to: scrolled) == nil)
    var recoloured = frame
    recoloured.background = TerminalColor(1, 2, 3)
    #expect(TerminalView.changedRows(from: frame, to: recoloured) == nil)
    var shorter = frame
    shorter.rows.removeLast()
    #expect(TerminalView.changedRows(from: frame, to: shorter) == nil)
    var narrower = frame
    narrower.columns -= 1
    #expect(TerminalView.changedRows(from: frame, to: narrower) == nil)

    let view = makeView(frame)
    defer { view.teardown() }
    view.setMarkedText("入力", selectedRange: NSRange(location: 2, length: 0),
                       replacementRange: NSRange(location: NSNotFound, length: 0))
    var typed = frame
    typed.rows[0][0].text = "Q"
    #expect(view.applyFrame(typed) == nil, "marked text redraws everything")
  }
}

/// Records the rects the view asks to redraw.
private final class RecordingTerminalView: TerminalView {
  var invalidated: [NSRect] = []

  override func setNeedsDisplay(_ invalidRect: NSRect) {
    invalidated.append(invalidRect)
    super.setNeedsDisplay(invalidRect)
  }
}

/// The cursor's look depends on its window being key, which no frame reports.
@Suite("Cursor redraw on key window changes")
@MainActor struct CursorKeyWindowRedrawTests {
  private func makeWindow() -> NSWindow {
    let window = NSWindow(contentRect: NSRect(x: -20000, y: -20000, width: 300, height: 200),
                          styleMask: [.titled], backing: .buffered, defer: false)
    window.isReleasedWhenClosed = false
    return window
  }

  private func post(_ name: Notification.Name, _ window: NSWindow) {
    NotificationCenter.default.post(name: name, object: window)
  }

  @Test func keyChangesOfItsWindowRedrawTheCursorCell() throws {
    let window = makeWindow()
    let view = RecordingTerminalView(frame: NSRect(x: 0, y: 0, width: 300, height: 200))
    view.session = IdleSession()
    defer {
      view.teardown()
      window.close()
    }
    window.contentView = view
    var frame = try VTScreen(columns: 10, rows: 4).frame()
    frame.cursorRow = 2
    frame.cursorColumn = 3
    view.terminalFrame = frame
    let cursor = view.cellRect(column: 3, row: 2)
    #expect(view.cursorRect == cursor)

    for name in [NSWindow.didResignKeyNotification, NSWindow.didBecomeKeyNotification] {
      view.invalidated = []
      post(name, window)
      #expect(view.invalidated == [cursor], "\(name.rawValue)")
    }

    // Another window's key changes do not concern this view.
    let other = makeWindow()
    defer { other.close() }
    view.invalidated = []
    post(NSWindow.didResignKeyNotification, other)
    post(NSWindow.didBecomeKeyNotification, other)
    #expect(view.invalidated.isEmpty)

    // Moved to the other window: its key changes count now, the old window's no longer do.
    other.contentView = view
    window.contentView = nil
    view.invalidated = []
    post(NSWindow.didBecomeKeyNotification, window)
    #expect(view.invalidated.isEmpty)
    post(NSWindow.didBecomeKeyNotification, other)
    #expect(view.invalidated == [cursor])
  }
}
