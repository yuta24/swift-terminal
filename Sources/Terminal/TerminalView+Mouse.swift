import AppKit
import GhosttyKit

// MARK: - Mouse

extension TerminalView {
  override public func updateTrackingAreas() {
    super.updateTrackingAreas()
    for area in trackingAreas {
      removeTrackingArea(area)
    }
    addTrackingArea(NSTrackingArea(
      rect: bounds,
      options: [.mouseMoved, .mouseEnteredAndExited, .activeInKeyWindow, .inVisibleRect],
      owner: self
    ))
  }

  override public func mouseDown(with event: NSEvent) {
    window?.makeFirstResponder(self)
    handleMouseButton(event, state: GHOSTTY_MOUSE_PRESS, button: GHOSTTY_MOUSE_LEFT)
  }

  override public func mouseUp(with event: NSEvent) {
    handleMouseButton(event, state: GHOSTTY_MOUSE_RELEASE, button: GHOSTTY_MOUSE_LEFT)
  }

  override public func rightMouseDown(with event: NSEvent) {
    guard let surface else {
      super.rightMouseDown(with: event)
      return
    }
    updateMousePosition(event)
    let mods = translateModifiers(event.modifierFlags)
    if ghostty_surface_mouse_button(surface, GHOSTTY_MOUSE_PRESS, GHOSTTY_MOUSE_RIGHT, mods) {
      return
    }
    super.rightMouseDown(with: event)
  }

  override public func rightMouseUp(with event: NSEvent) {
    guard let surface else {
      super.rightMouseUp(with: event)
      return
    }
    updateMousePosition(event)
    let mods = translateModifiers(event.modifierFlags)
    if ghostty_surface_mouse_button(surface, GHOSTTY_MOUSE_RELEASE, GHOSTTY_MOUSE_RIGHT, mods) {
      return
    }
    super.rightMouseUp(with: event)
  }

  override public func mouseMoved(with event: NSEvent) {
    updateMousePosition(event)
  }

  override public func mouseDragged(with event: NSEvent) {
    updateMousePosition(event)
  }

  override public func scrollWheel(with event: NSEvent) {
    guard let surface else { return }
    ghostty_surface_mouse_scroll(
      surface,
      event.scrollingDeltaX,
      event.scrollingDeltaY,
      event.hasPreciseScrollingDeltas ? 1 : 0
    )
  }

  private func handleMouseButton(
    _ event: NSEvent,
    state: ghostty_input_mouse_state_e,
    button: ghostty_input_mouse_button_e
  ) {
    guard let surface else { return }
    updateMousePosition(event)
    let mods = translateModifiers(event.modifierFlags)
    _ = ghostty_surface_mouse_button(surface, state, button, mods)
  }

  private func updateMousePosition(_ event: NSEvent) {
    guard let surface else { return }
    let point = convert(event.locationInWindow, from: nil)
    let mods = translateModifiers(event.modifierFlags)
    ghostty_surface_mouse_pos(surface, point.x, point.y, mods)
  }
}
