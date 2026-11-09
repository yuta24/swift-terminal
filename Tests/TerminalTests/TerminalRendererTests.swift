import AppKit
@testable import Terminal
@testable import TerminalSession
import Testing

@Suite("Core Text renderer")
@MainActor struct TerminalRendererTests {
  @Test func drawsGridAndMarkedText() throws {
    let screen = try VTScreen(columns: 24, rows: 4)
    screen.configureColors(["background": "#123456", "foreground": "#ffffff"])
    screen.feed(Data("\u{1b}[1;3;4mHello 日e\u{301}\u{1b}[0m\r\nsecond row".utf8))
    let view = TerminalView(frame: NSRect(x: 0, y: 0, width: 240, height: 100))
    defer { view.teardown() }
    view.terminalFrame = screen.frame()
    view.setMarkedText("入力", selectedRange: NSRange(location: 2, length: 0),
                       replacementRange: NSRange(location: NSNotFound, length: 0))
    let bitmap = try #require(view.bitmapImageRepForCachingDisplay(in: view.bounds))
    view.cacheDisplay(in: view.bounds, to: bitmap)
    // The area below the grid uses the configured VT background.
    let background = try #require(bitmap.colorAt(x: 200, y: 90)?.usingColorSpace(.sRGB))
    #expect(abs(background.redComponent - 0x12 / 255.0) < 0.02)
    #expect(abs(background.greenComponent - 0x34 / 255.0) < 0.02)
    var lightPixels = 0
    for y in 0 ..< min(35, bitmap.pixelsHigh) {
      for x in 0 ..< min(180, bitmap.pixelsWide) {
        if let color = bitmap.colorAt(x: x, y: y)?.usingColorSpace(.sRGB), color.redComponent > 0.8 {
          lightPixels += 1
        }
      }
    }
    #expect(lightPixels > 30, "Core Text must draw visible glyphs, not only backgrounds")
    #expect(view.hasMarkedText())
    view.insertText("日本語", replacementRange: NSRange(location: NSNotFound, length: 0))
    #expect(!view.hasMarkedText())
  }
}
