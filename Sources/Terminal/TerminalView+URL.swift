import AppKit
import GhosttyKit

// MARK: - Mouse Cursor Shape

extension TerminalView {
  func setCursorShape(_ shape: ghostty_action_mouse_shape_e) {
    let cursor: NSCursor = switch shape {
    case GHOSTTY_MOUSE_SHAPE_POINTER: .pointingHand
    case GHOSTTY_MOUSE_SHAPE_TEXT: .iBeam
    case GHOSTTY_MOUSE_SHAPE_CROSSHAIR: .crosshair
    case GHOSTTY_MOUSE_SHAPE_GRAB: .openHand
    case GHOSTTY_MOUSE_SHAPE_GRABBING: .closedHand
    case GHOSTTY_MOUSE_SHAPE_NOT_ALLOWED: .operationNotAllowed
    case GHOSTTY_MOUSE_SHAPE_CONTEXT_MENU: .contextualMenu
    case GHOSTTY_MOUSE_SHAPE_COL_RESIZE: .resizeLeftRight
    case GHOSTTY_MOUSE_SHAPE_ROW_RESIZE: .resizeUpDown
    case GHOSTTY_MOUSE_SHAPE_N_RESIZE, GHOSTTY_MOUSE_SHAPE_S_RESIZE,
         GHOSTTY_MOUSE_SHAPE_NS_RESIZE: .resizeUpDown
    case GHOSTTY_MOUSE_SHAPE_E_RESIZE, GHOSTTY_MOUSE_SHAPE_W_RESIZE,
         GHOSTTY_MOUSE_SHAPE_EW_RESIZE: .resizeLeftRight
    default: .arrow
    }
    guard cursor != currentCursor else { return }
    currentCursor = cursor
    window?.invalidateCursorRects(for: self)
  }
}

// MARK: - Open URL

private let allowedSchemes: Set<String> = ["http", "https", "mailto"]

extension TerminalView {
  func openUrl(_ urlString: String) {
    guard let url = URL(string: urlString),
          let scheme = url.scheme?.lowercased(),
          allowedSchemes.contains(scheme) else { return }
    NSWorkspace.shared.open(url)
  }
}
