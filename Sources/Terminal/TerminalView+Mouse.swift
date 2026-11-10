import AppKit
import GhosttyVt
import TerminalSession

extension TerminalView {
  override public func updateTrackingAreas() {
    super.updateTrackingAreas()
    for area in trackingAreas {
      removeTrackingArea(area)
    }
    addTrackingArea(NSTrackingArea(rect: bounds,
                                   options: [.mouseMoved, .mouseEnteredAndExited, .activeInKeyWindow, .inVisibleRect],
                                   owner: self))
  }

  override public func mouseDown(with event: NSEvent) {
    window?.makeFirstResponder(self)
    if event.modifierFlags.contains(.command), let link = url(at: event) {
      openUrl(link)
      return
    }
    mousePressed = true
    if reportsMouse(event) { reportMouse(event, button: GHOSTTY_MOUSE_BUTTON_LEFT, action: GHOSTTY_MOUSE_ACTION_PRESS)
    } else { select(
      event,
      phase: 0
    ) }
  }

  override public func mouseUp(with event: NSEvent) {
    if reportsMouse(event) {
      reportMouse(event, button: GHOSTTY_MOUSE_BUTTON_LEFT, action: GHOSTTY_MOUSE_ACTION_RELEASE)
    } else if mousePressed {
      select(event, phase: 2)
    }
    mousePressed = false
  }

  override public func mouseDragged(with event: NSEvent) {
    if reportsMouse(event) { reportMouse(event, button: GHOSTTY_MOUSE_BUTTON_LEFT, action: GHOSTTY_MOUSE_ACTION_MOTION)
    } else { select(event, phase: 1) }
  }

  override public func mouseMoved(with event: NSEvent) {
    if reportsMouse(event) { reportMouse(
      event,
      button: GHOSTTY_MOUSE_BUTTON_UNKNOWN,
      action: GHOSTTY_MOUSE_ACTION_MOTION
    ) }
    onHoverUrlChange?(url(at: event))
  }

  override public func rightMouseDown(with event: NSEvent) {
    if reportsMouse(event) { reportMouse(event, button: GHOSTTY_MOUSE_BUTTON_RIGHT, action: GHOSTTY_MOUSE_ACTION_PRESS)
    } else { super.rightMouseDown(with: event) }
  }

  override public func rightMouseUp(with event: NSEvent) {
    if reportsMouse(event) {
      reportMouse(event, button: GHOSTTY_MOUSE_BUTTON_RIGHT, action: GHOSTTY_MOUSE_ACTION_RELEASE)
    }
  }

  override public func otherMouseDown(with event: NSEvent) {
    reportMouse(event, button: GHOSTTY_MOUSE_BUTTON_MIDDLE, action: GHOSTTY_MOUSE_ACTION_PRESS)
  }

  override public func otherMouseUp(with event: NSEvent) {
    reportMouse(event, button: GHOSTTY_MOUSE_BUTTON_MIDDLE, action: GHOSTTY_MOUSE_ACTION_RELEASE)
  }

  override public func scrollWheel(with event: NSEvent) {
    scrollRemainder += event.hasPreciseScrollingDeltas ? event.scrollingDeltaY / cellSize.height : event.scrollingDeltaY
    let lines = Int(scrollRemainder)
    scrollRemainder -= CGFloat(lines)
    guard lines != 0 else { return }
    if reportsMouse(event) {
      for _ in 0 ..< min(100, abs(lines)) {
        reportMouse(event, button: lines > 0 ? GHOSTTY_MOUSE_BUTTON_FOUR : GHOSTTY_MOUSE_BUTTON_FIVE,
                    action: GHOSTTY_MOUSE_ACTION_PRESS)
      }
    } else { session?.scroll(delta: -lines) }
  }

  private func reportsMouse(_ event: NSEvent) -> Bool {
    mouseReporting && !event.modifierFlags.contains(.shift)
  }

  private func reportMouse(_ event: NSEvent, button: GhosttyMouseButton, action: GhosttyMouseAction) {
    let point = convert(event.locationInWindow, from: nil)
    let scale = window?.backingScaleFactor ?? 2
    session?.mouse(x: point.x * scale, y: point.y * scale, button: button.rawValue,
                   action: action.rawValue, modifiers: translateModifiers(event.modifierFlags))
  }

  private func select(_ event: NSEvent, phase: Int) {
    let point = convert(event.locationInWindow, from: nil)
    let scale = window?.backingScaleFactor ?? 2
    session?.select(TerminalSelectionInput(
      x: Int(point.x / cellSize.width), y: Int(point.y / cellSize.height),
      phase: phase, clicks: event.clickCount, rectangle: event.modifierFlags.contains(.option),
      pixelX: point.x * scale, pixelY: point.y * scale
    ))
  }

  private func url(at event: NSEvent) -> String? {
    let point = convert(event.locationInWindow, from: nil)
    let y = Int(point.y / cellSize.height), x = Int(point.x / cellSize.width)
    guard let rows = terminalFrame?.rows, rows.indices.contains(y), rows[y].indices.contains(x) else { return nil }
    let row = rows[y]
    var start = x, end = x
    while start > 0, !row[start - 1].text.trimmingCharacters(in: .whitespaces).isEmpty {
      start -= 1
    }
    while end + 1 < row.count, !row[end + 1].text.trimmingCharacters(in: .whitespaces).isEmpty {
      end += 1
    }
    let text = row[start ... end].map(\.text).joined()
    return text.hasPrefix("https://") || text.hasPrefix("http://") ? text : nil
  }
}
