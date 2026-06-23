import AppKit

// MARK: - Font Size

extension TerminalView {
  @objc public func increaseFontSize(_ sender: Any?) {
    performBindingAction("increase_font_size:1")
  }

  @objc public func decreaseFontSize(_ sender: Any?) {
    performBindingAction("decrease_font_size:1")
  }

  @objc public func resetFontSize(_ sender: Any?) {
    performBindingAction("reset_font_size")
  }
}
