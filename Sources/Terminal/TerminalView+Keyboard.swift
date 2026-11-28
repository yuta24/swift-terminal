import AppKit
import GhosttyVt
import TerminalSession

extension TerminalView {
  override public func keyDown(with event: NSEvent) {
    if isChildExited { onClose?()
      return
    }
    // App menu equivalents handle Command shortcuts before keyDown.
    let hadMarkedText = hasMarkedText()
    currentKeyEvent = event
    keyTextAccumulator = []
    defer { currentKeyEvent = nil
      keyTextAccumulator = nil
    }
    interpretKeyEvents([event])
    let action = event.isARepeat ? GHOSTTY_KEY_ACTION_REPEAT : GHOSTTY_KEY_ACTION_PRESS
    if let text = keyTextAccumulator, !text.isEmpty {
      for part in text {
        sendKey(event, text: part, action: action, composing: false)
      }
    } else {
      sendKey(event, text: event.ghosttyCharacters ?? "", action: action,
              composing: hasMarkedText() || hadMarkedText)
    }
    cursorPhase = true
    setNeedsDisplay(cursorRect)
  }

  override public func keyUp(with event: NSEvent) {
    guard !isChildExited else { return }
    sendKey(event, text: "", action: GHOSTTY_KEY_ACTION_RELEASE, composing: hasMarkedText())
  }

  override public func flagsChanged(with event: NSEvent) {
    let pressed: Bool
    switch event.keyCode {
    case 0x38, 0x3C: pressed = event.modifierFlags.contains(.shift)
    case 0x3B, 0x3E: pressed = event.modifierFlags.contains(.control)
    case 0x3A, 0x3D: pressed = event.modifierFlags.contains(.option)
    case 0x37, 0x36: pressed = event.modifierFlags.contains(.command)
    case 0x39: pressed = event.modifierFlags.contains(.capsLock)
    default: return
    }
    sendKey(event, text: "", action: pressed ? GHOSTTY_KEY_ACTION_PRESS : GHOSTTY_KEY_ACTION_RELEASE,
            composing: hasMarkedText())
  }

  private func sendKey(_ event: NSEvent, text: String, action: GhosttyKeyAction, composing: Bool) {
    // Control characters are encoded from the key + modifiers, never inserted as text.
    let printable = text.unicodeScalars.first.map { $0.value >= 0x20 } == true ? text : ""
    session?.key(TerminalKeyInput(code: translateKeyCode(event.keyCode).rawValue,
                                  modifiers: translateModifiers(event.modifierFlags),
                                  consumedModifiers: translateModifiers(event.modifierFlags.subtracting([
                                    .control,
                                    .command
                                  ])),
                                  text: printable,
                                  unshifted: event.characters(byApplyingModifiers: [])?.unicodeScalars.first?
                                    .value ?? 0,
                                  action: action.rawValue, composing: composing))
  }
}
