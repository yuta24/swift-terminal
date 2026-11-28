import AppKit
import Synchronization
import TerminalSession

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

/// Programs' clipboard requests (OSC 52) that need the UI: reads, and writes set to `ask`.
extension TerminalView {
  /// The longest part of the text shown when a program asks to write it.
  static let clipboardPreviewLength = 500

  func answerClipboard(_ request: ClipboardRequest, _ responder: ClipboardResponder) {
    // Not in a window (or moved out of one): nobody can see which pane asks, even to read
    // without asking.
    guard !tornDown, window != nil, responder.isStillPermitted else { return responder.reply(.denied) }
    if case .read(confirm: false) = request {
      return responder.reply(.text(NSPasteboard.general.string(forType: .string) ?? ""))
    }
    // A pane the person cannot see (a background tab, an occluded or hidden pane), or one
    // without the keyboard focus, is not asked about: the sheet could not tell it from the
    // focused pane (titles and directories can match, and programs set titles).
    guard isPaneVisible, hasClipboardFocus, let window else { return responder.reply(.denied) }
    let alert = NSAlert()
    alert.alertStyle = .warning
    alert.messageText = Self.clipboardPromptTitle(request)
    alert.informativeText = clipboardPromptDetail(request)
    alert.addButton(withTitle: "Allow")
    alert.addButton(withTitle: "Deny")
    alert.buttons.last?.keyEquivalent = "\u{1b}"
    clipboardPrompts.add(responder)
    // Answered, timed out, denied by a stricter policy, or the pane closed or left its window:
    // take the prompt down.
    responder.onFinish { [clipboardPrompts, weak window, weak alert] in
      clipboardPrompts.remove(responder)
      DispatchQueue.main.async {
        guard let window, let sheet = alert?.window, sheet.sheetParent === window else { return }
        window.endSheet(sheet, returnCode: .abort)
      }
    }
    presentClipboardPrompt(alert, window) { response in
      Self.finishClipboardPrompt(request, responder, allowed: response == .alertFirstButtonReturn)
    }
  }

  static func showClipboardSheet(_ alert: NSAlert, _ window: NSWindow,
                                 _ completion: @escaping (NSApplication.ModalResponse) -> Void) {
    alert.beginSheetModal(for: window, completionHandler: completion)
  }

  /// The person answered the sheet. Allowing still needs the current policy to permit it (a
  /// reload may have made it stricter while the sheet was up).
  static func finishClipboardPrompt(_ request: ClipboardRequest, _ responder: ClipboardResponder, allowed: Bool) {
    guard allowed, responder.isStillPermitted else { return responder.reply(.denied) }
    if case .read = request {
      responder.reply(.text(NSPasteboard.general.string(forType: .string) ?? ""))
    } else {
      responder.reply(.allowed)
    }
  }

  /// The view or a view above it was hidden (a tab switch, a zoomed split): deny the
  /// questions it has up, which would otherwise stay up for a pane the person cannot see.
  override public func viewDidHide() {
    super.viewDidHide()
    clipboardPrompts.denyAll()
  }

  /// The focused pane: its window has the keyboard focus, the view is its first responder, and
  /// the app has not moved focus to another split (`setFocus(false)`).
  var hasClipboardFocus: Bool {
    guard let window, wantsFocus, window.firstResponder === self else { return false }
    return windowHasKeyFocus(window)
  }

  /// The window is key, or its own sheet is: showing a question's sheet makes the sheet the
  /// key window, which must not count as the pane losing focus.
  static func windowIsKeyOrShowingSheet(_ window: NSWindow) -> Bool {
    window.isKeyWindow || window.attachedSheet?.isKeyWindow == true || NSApp.keyWindow?.sheetParent === window
  }

  /// Watches windows losing key status while questions are up (`clipboardWindowDidResignKey`).
  /// Selector-based, so it goes away with the view.
  func observeClipboardFocus() {
    NotificationCenter.default.addObserver(self, selector: #selector(clipboardWindowDidResignKey(_:)),
                                           name: NSWindow.didResignKeyNotification, object: nil)
  }

  /// A window lost key status: when it was this pane's (or its sheet), deny the questions this
  /// pane has up once focus has settled. Checked on the next turn so that the key status moving
  /// from the window to its own sheet, or back, is not taken for a loss.
  @objc func clipboardWindowDidResignKey(_ notification: Notification) {
    guard !clipboardPrompts.isEmpty, let window, let resigned = notification.object as? NSWindow,
          resigned === window || resigned.sheetParent === window else { return }
    DispatchQueue.main.async { [weak self] in
      guard let self, !hasClipboardFocus else { return }
      clipboardPrompts.denyAll()
    }
  }

  /// Shown, in its window, and not in a background tab or behind another pane.
  var isPaneVisible: Bool {
    window != nil && tabVisible && !isHiddenOrHasHiddenAncestor
  }

  static func clipboardPromptTitle(_ request: ClipboardRequest) -> String {
    if case .read = request { return "Allow a program to read the clipboard?" }
    return "Allow a program to write to the clipboard?"
  }

  /// Names this pane by its own title and working directory, not the window's (which is the
  /// selected tab's).
  func clipboardPromptDetail(_ request: ClipboardRequest) -> String {
    var pane = paneTitle.flatMap { $0.isEmpty ? nil : "\"\($0)\"" } ?? "this pane"
    if let directory = currentWorkingDirectory, !directory.isEmpty { pane += " (\(directory))" }
    switch request {
    case .read:
      return "A program in \(pane) wants to read what you copied."
    case let .write(text):
      let preview = text.count > Self.clipboardPreviewLength
        ? String(text.prefix(Self.clipboardPreviewLength)) + "…" : text
      return "A program in \(pane) wants to copy:\n\n\(preview)"
    }
  }
}

/// The clipboard questions a `TerminalView` has up. Sendable so that `deinit` can deny them.
final class ClipboardPrompts: Sendable {
  private let open = Mutex<[ObjectIdentifier: ClipboardResponder]>([:])

  func add(_ responder: ClipboardResponder) {
    open.withLock { $0[ObjectIdentifier(responder)] = responder }
  }

  func remove(_ responder: ClipboardResponder) {
    _ = open.withLock { $0.removeValue(forKey: ObjectIdentifier(responder)) }
  }

  var isEmpty: Bool {
    open.withLock(\.isEmpty)
  }

  /// Denies every open question; each takes its sheet down (`onFinish`).
  func denyAll() {
    let responders = open.withLock { open -> [ClipboardResponder] in
      defer { open.removeAll() }
      return Array(open.values)
    }
    responders.forEach { $0.reply(.denied) }
  }
}
