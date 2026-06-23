import AppKit
import GhosttyKit
import QuartzCore

// MARK: - Cursor

extension TerminalView {
  override public func resetCursorRects() {
    addCursorRect(bounds, cursor: currentCursor)
  }
}

// MARK: - Rendering

extension TerminalView {
  /// libghostty のサーフェスを描画する。レンダーコールバックから呼び出される。
  nonisolated func render() {
    surfaceLock.lock()
    guard let surface else {
      surfaceLock.unlock()
      return
    }
    ghostty_surface_draw(surface)
    surfaceLock.unlock()
  }
}

// MARK: - Background Color

extension TerminalView {
  /// OSC 11 による背景色変更を CAMetalLayer に反映する。
  func updateBackgroundColor(r: CGFloat, g: CGFloat, b: CGFloat) {
    (layer as? CAMetalLayer)?.backgroundColor = CGColor(red: r, green: g, blue: b, alpha: 1)
  }
}
