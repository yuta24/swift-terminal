import AppKit

extension TerminalView {
  @objc public func copy(_ sender: Any?) {
    session?.copySelection()
  }

  @objc public func paste(_ sender: Any?) {
    if let text = NSPasteboard.general.string(forType: .string) { session?.paste(text) }
  }

  @objc public func pasteAsPlainText(_ sender: Any?) {
    paste(sender)
  }

  @objc override public func selectAll(_ sender: Any?) {
    session?.selectAll()
  }

  func performBindingAction(_ action: String) {
    if action.hasPrefix("scroll_to_row:"), let row = Int(action.dropFirst(14)) { session?.scroll(toRow: row)
      return
    }
    if action.hasPrefix("search:") { session?.search(String(action.dropFirst(7)))
      return
    }
    switch action {
    case "copy_to_clipboard": copy(nil)
    case "paste_from_clipboard": paste(nil)
    case "select_all": selectAll(nil)
    case "increase_font_size:1": fontSize = min(96, fontSize + 1)
      updateFont()
    case "decrease_font_size:1": fontSize = max(6, fontSize - 1)
      updateFont()
    case "reset_font_size": fontSize = GhosttyApp.shared.fontSize
      updateFont()
    case "navigate_search:next": session?.navigateSearch(forward: true)
    case "navigate_search:previous": session?.navigateSearch(forward: false)
    case "end_search": session?.search(nil)
    default: break
    }
  }

  override public func menu(for event: NSEvent) -> NSMenu? {
    let menu = NSMenu()
    menu.addItem(withTitle: "Copy", action: #selector(copy(_:)), keyEquivalent: "")
    menu.addItem(withTitle: "Paste", action: #selector(paste(_:)), keyEquivalent: "")
    menu.addItem(.separator())
    menu.addItem(withTitle: "Select All", action: #selector(selectAll(_:)), keyEquivalent: "")
    return menu
  }
}

extension TerminalView: NSMenuItemValidation {
  public func validateMenuItem(_ menuItem: NSMenuItem) -> Bool {
    if menuItem.action == #selector(copy(_:)) {
      return terminalFrame?.rows.contains { $0.contains { $0.selected } } == true
    }
    return true
  }
}
