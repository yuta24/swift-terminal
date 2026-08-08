import AppKit
import GhosttyKit

// MARK: - Keyboard

extension TerminalView {
  override public func keyDown(with event: NSEvent) {
    // 子プロセス終了後は任意のキーでサーフェスをクローズする。
    //
    // `ghostty_surface_request_close` は子プロセス終了後のサーフェスでは
    // close コールバックを発火しないため、libghostty を経由せず直接通知する。
    if isChildExited {
      onClose?()
      return
    }

    guard let surface else {
      interpretKeyEvents([event])
      return
    }

    let mods = translateModifiers(event.modifierFlags)
    let translationMods = ghostty_surface_key_translation_mods(surface, mods)

    if consumeAsBinding(event, surface: surface, translationMods: translationMods) {
      return
    }

    let markedTextBefore = markedTextStorage.length > 0

    currentKeyEvent = event
    keyTextAccumulator = []
    defer {
      keyTextAccumulator = nil
      currentKeyEvent = nil
    }

    interpretKeyEvents([event])

    let composing = markedTextStorage.length > 0 || markedTextBefore
    let action = event.isARepeat ? GHOSTTY_ACTION_REPEAT : GHOSTTY_ACTION_PRESS

    if let list = keyTextAccumulator, !list.isEmpty {
      for text in list {
        sendKeyEvent(
          action,
          event: event,
          translationMods: translationMods,
          text: text
        )
      }
    } else {
      sendKeyEvent(
        action,
        event: event,
        translationMods: translationMods,
        text: event.ghosttyCharacters,
        composing: composing
      )
    }
  }

  /// キーイベントが libghostty のキーバインドとして消費された場合に `true` を返す。
  ///
  /// IME の未確定テキストがある間はバインドを評価しない。
  private func consumeAsBinding(
    _ event: NSEvent,
    surface: ghostty_surface_t,
    translationMods: ghostty_input_mods_e
  ) -> Bool {
    guard markedTextStorage.length == 0 else { return false }

    var input = ghostty_input_key_s()
    input.action = event.isARepeat ? GHOSTTY_ACTION_REPEAT : GHOSTTY_ACTION_PRESS
    input.mods = translationMods
    input.consumed_mods = GHOSTTY_MODS_NONE
    input.keycode = UInt32(event.keyCode)
    input.composing = false

    var flags = GHOSTTY_BINDING_FLAGS_CONSUMED
    guard ghostty_surface_key_is_binding(surface, input, &flags) else { return false }
    _ = ghostty_surface_key(surface, input)
    return true
  }

  override public func keyUp(with event: NSEvent) {
    guard !isChildExited, let surface else { return }

    var input = ghostty_input_key_s()
    input.action = GHOSTTY_ACTION_RELEASE
    input.mods = translateModifiers(event.modifierFlags)
    input.consumed_mods = GHOSTTY_MODS_NONE
    input.keycode = UInt32(event.keyCode)
    _ = ghostty_surface_key(surface, input)
  }

  override public func flagsChanged(with event: NSEvent) {
    guard let surface else { return }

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
    input.keycode = UInt32(event.keyCode)
    _ = ghostty_surface_key(surface, input)
  }

  private func sendKeyEvent(
    _ action: ghostty_input_action_e,
    event: NSEvent,
    translationMods: ghostty_input_mods_e,
    text: String?,
    composing: Bool = false
  ) {
    guard let surface else { return }

    var input = ghostty_input_key_s()
    input.action = action
    input.mods = translationMods
    input.consumed_mods = translateModifiers(
      event.modifierFlags.subtracting([.control, .command])
    )
    input.keycode = UInt32(event.keyCode)
    input.composing = composing

    input.unshifted_codepoint = 0
    if let chars = event.characters(byApplyingModifiers: []),
       let codepoint = chars.unicodeScalars.first {
      input.unshifted_codepoint = codepoint.value
    }

    if let text, !text.isEmpty,
       let first = text.utf8.first, first >= 0x20 {
      text.withCString { cstr in
        input.text = cstr
        _ = ghostty_surface_key(surface, input)
      }
    } else {
      _ = ghostty_surface_key(surface, input)
    }
  }
}
