import AppKit
import QuartzCore

// MARK: - Background Color

extension TerminalView {
  /// OSC 11 による背景色変更を CAMetalLayer に反映する。
  func updateBackgroundColor(r: CGFloat, g: CGFloat, b: CGFloat) {
    (layer as? CAMetalLayer)?.backgroundColor = CGColor(red: r, green: g, blue: b, alpha: 1)
  }
}
