import AppKit
import GhosttyKit

private func keyText(from event: NSEvent) -> String? {
  guard let raw = event.characters, !raw.isEmpty else { return nil }
  guard raw.unicodeScalars.count == 1,
        let scalar = raw.unicodeScalars.first else { return raw }
  if scalar.value >= 0xF700, scalar.value <= 0xF8FF { return nil }
  if scalar.value < 0x20 {
    guard let derived = event.characters(byApplyingModifiers:
      event.modifierFlags.subtracting(.control)), !derived.isEmpty else { return nil }
    return derived
  }
  return raw
}

// MARK: - Keyboard

extension TerminalView {
  override public func keyDown(with event: NSEvent) {
    guard let surface else {
      super.keyDown(with: event)
      return
    }

    let key = translateKeyCode(event.keyCode)
    let mods = translateModifiers(event.modifierFlags)
    let translationMods = ghostty_surface_key_translation_mods(surface, mods)

    if key != GHOSTTY_KEY_UNIDENTIFIED, markedTextStorage.length == 0 {
      var input = ghostty_input_key_s()
      input.action = event.isARepeat ? GHOSTTY_ACTION_REPEAT : GHOSTTY_ACTION_PRESS
      input.mods = translationMods
      input.consumed_mods = GHOSTTY_MODS_NONE
      input.keycode = UInt32(key.rawValue)
      input.composing = false

      var flags = GHOSTTY_BINDING_FLAGS_CONSUMED
      if ghostty_surface_key_is_binding(surface, input, &flags) {
        _ = ghostty_surface_key(surface, input)
        return
      }
    }

    currentKeyEvent = event
    keyEventHandled = false
    interpretKeyEvents([event])

    if !keyEventHandled {
      let unshifted = event.characters(byApplyingModifiers: [])?.unicodeScalars.first
        .map { UInt32($0.value) } ?? 0

      var input = ghostty_input_key_s()
      input.action = event.isARepeat ? GHOSTTY_ACTION_REPEAT : GHOSTTY_ACTION_PRESS
      input.mods = translationMods
      input.keycode = UInt32(key.rawValue)
      input.unshifted_codepoint = unshifted
      input.composing = false

      if let text = keyText(from: event) {
        input.consumed_mods = translateModifiers(
          event.modifierFlags.subtracting([.control, .command])
        )
        text.withCString { cstr in
          input.text = cstr
          _ = ghostty_surface_key(surface, input)
        }
      } else {
        input.consumed_mods = GHOSTTY_MODS_NONE
        _ = ghostty_surface_key(surface, input)
      }
    }

    currentKeyEvent = nil
  }

  override public func keyUp(with event: NSEvent) {
    let key = translateKeyCode(event.keyCode)
    guard let surface, key != GHOSTTY_KEY_UNIDENTIFIED else { return }

    var input = ghostty_input_key_s()
    input.action = GHOSTTY_ACTION_RELEASE
    input.mods = translateModifiers(event.modifierFlags)
    input.consumed_mods = GHOSTTY_MODS_NONE
    input.keycode = UInt32(key.rawValue)
    _ = ghostty_surface_key(surface, input)
  }

  override public func flagsChanged(with event: NSEvent) {
    let key = translateKeyCode(event.keyCode)
    guard let surface, key != GHOSTTY_KEY_UNIDENTIFIED else { return }

    let flags = event.modifierFlags
    let pressed: Bool
    switch event.keyCode {
    case 0x38, 0x3C: pressed = flags.contains(.shift)
    case 0x3B, 0x3E: pressed = flags.contains(.control)
    case 0x3A, 0x3D: pressed = flags.contains(.option)
    case 0x37, 0x36: pressed = flags.contains(.command)
    case 0x39: pressed = flags.contains(.capsLock)
    default: return
    }

    var input = ghostty_input_key_s()
    input.action = pressed ? GHOSTTY_ACTION_PRESS : GHOSTTY_ACTION_RELEASE
    input.mods = translateModifiers(flags)
    input.consumed_mods = GHOSTTY_MODS_NONE
    input.keycode = UInt32(key.rawValue)
    _ = ghostty_surface_key(surface, input)
  }
}
