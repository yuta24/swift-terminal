import AppKit
import GhosttyKit

// MARK: - Clipboard Actions

extension TerminalView {
  @objc public func copy(_ sender: Any?) {
    performBindingAction("copy_to_clipboard")
  }

  @objc public func paste(_ sender: Any?) {
    performBindingAction("paste_from_clipboard")
  }

  @objc public func pasteAsPlainText(_ sender: Any?) {
    paste(sender)
  }

  @objc override public func selectAll(_ sender: Any?) {
    performBindingAction("select_all")
  }

  func performBindingAction(_ action: String) {
    guard let surface else { return }
    _ = ghostty_surface_binding_action(
      surface, action, UInt(action.lengthOfBytes(using: .utf8))
    )
  }
}

// MARK: - Menu Validation

extension TerminalView: NSMenuItemValidation {
  public func validateMenuItem(_ menuItem: NSMenuItem) -> Bool {
    switch menuItem.action {
    case #selector(copy(_:)):
      guard let surface else { return false }
      return ghostty_surface_has_selection(surface)
    default:
      return true
    }
  }
}

// MARK: - Context Menu

extension TerminalView {
  override public func menu(for event: NSEvent) -> NSMenu? {
    guard let surface else { return nil }

    let menu = NSMenu()

    if ghostty_surface_has_selection(surface) {
      menu.addItem(withTitle: "Copy", action: #selector(copy(_:)), keyEquivalent: "")
    }
    menu.addItem(withTitle: "Paste", action: #selector(paste(_:)), keyEquivalent: "")
    menu.addItem(.separator())
    menu.addItem(withTitle: "Select All", action: #selector(selectAll(_:)), keyEquivalent: "")

    return menu
  }
}

// MARK: - Clipboard Confirmation

extension TerminalView {
  func showClipboardConfirmation(
    contents: String,
    state: UnsafeMutableRawPointer?,
    request: ghostty_clipboard_request_e
  ) {
    guard surface != nil, let window else {
      if let surface {
        "".withCString { ptr in
          ghostty_surface_complete_clipboard_request(surface, ptr, state, true)
        }
      }
      return
    }

    let title: String
    let message: String
    switch request {
    case GHOSTTY_CLIPBOARD_REQUEST_PASTE:
      title = "Potentially Unsafe Paste"
      message = "The text being pasted may contain commands that could be executed. Do you want to continue?"
    case GHOSTTY_CLIPBOARD_REQUEST_OSC_52_READ:
      title = "Authorize Clipboard Access"
      message = "An application is requesting to read the clipboard."
    case GHOSTTY_CLIPBOARD_REQUEST_OSC_52_WRITE:
      title = "Authorize Clipboard Access"
      message = "An application is requesting to write to the clipboard."
    default:
      title = "Clipboard Access"
      message = "An application is requesting clipboard access."
    }

    let displayContents = contents.count > 500
      ? String(contents.prefix(500)) + "…"
      : contents

    let alert = NSAlert()
    alert.alertStyle = .warning
    alert.messageText = title
    alert.informativeText = "\(message)\n\n\(displayContents)"
    alert.addButton(withTitle: "Allow")
    alert.addButton(withTitle: "Deny")

    alert.beginSheetModal(for: window) { [weak self] response in
      guard let surface = self?.surface else { return }
      if response == .alertFirstButtonReturn {
        contents.withCString { ptr in
          ghostty_surface_complete_clipboard_request(surface, ptr, state, true)
        }
      } else {
        "".withCString { ptr in
          ghostty_surface_complete_clipboard_request(surface, ptr, state, true)
        }
      }
    }
  }
}
