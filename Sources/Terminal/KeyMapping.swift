import AppKit
import GhosttyKit

/// macOS のハードウェアキーコードを libghostty のキー列挙値に変換する。
/// - Parameter keyCode: `NSEvent.keyCode` の値。
/// - Returns: 対応する `ghostty_input_key_e`。不明なキーの場合は `GHOSTTY_KEY_UNIDENTIFIED`。
func translateKeyCode(_ keyCode: UInt16) -> ghostty_input_key_e { // swiftlint:disable:this function_body_length
  switch keyCode {
  // Letters
  case 0x00: GHOSTTY_KEY_A
  case 0x01: GHOSTTY_KEY_S
  case 0x02: GHOSTTY_KEY_D
  case 0x03: GHOSTTY_KEY_F
  case 0x04: GHOSTTY_KEY_H
  case 0x05: GHOSTTY_KEY_G
  case 0x06: GHOSTTY_KEY_Z
  case 0x07: GHOSTTY_KEY_X
  case 0x08: GHOSTTY_KEY_C
  case 0x09: GHOSTTY_KEY_V
  case 0x0B: GHOSTTY_KEY_B
  case 0x0C: GHOSTTY_KEY_Q
  case 0x0D: GHOSTTY_KEY_W
  case 0x0E: GHOSTTY_KEY_E
  case 0x0F: GHOSTTY_KEY_R
  case 0x10: GHOSTTY_KEY_Y
  case 0x11: GHOSTTY_KEY_T
  case 0x1F: GHOSTTY_KEY_O
  case 0x20: GHOSTTY_KEY_U
  case 0x22: GHOSTTY_KEY_I
  case 0x23: GHOSTTY_KEY_P
  case 0x25: GHOSTTY_KEY_L
  case 0x26: GHOSTTY_KEY_J
  case 0x28: GHOSTTY_KEY_K
  case 0x2D: GHOSTTY_KEY_N
  case 0x2E: GHOSTTY_KEY_M
  // Digits
  case 0x12: GHOSTTY_KEY_DIGIT_1
  case 0x13: GHOSTTY_KEY_DIGIT_2
  case 0x14: GHOSTTY_KEY_DIGIT_3
  case 0x15: GHOSTTY_KEY_DIGIT_4
  case 0x17: GHOSTTY_KEY_DIGIT_5
  case 0x16: GHOSTTY_KEY_DIGIT_6
  case 0x1A: GHOSTTY_KEY_DIGIT_7
  case 0x1C: GHOSTTY_KEY_DIGIT_8
  case 0x19: GHOSTTY_KEY_DIGIT_9
  case 0x1D: GHOSTTY_KEY_DIGIT_0
  // Punctuation
  case 0x18: GHOSTTY_KEY_EQUAL
  case 0x1B: GHOSTTY_KEY_MINUS
  case 0x1E: GHOSTTY_KEY_BRACKET_RIGHT
  case 0x21: GHOSTTY_KEY_BRACKET_LEFT
  case 0x27: GHOSTTY_KEY_QUOTE
  case 0x29: GHOSTTY_KEY_SEMICOLON
  case 0x2A: GHOSTTY_KEY_BACKSLASH
  case 0x2B: GHOSTTY_KEY_COMMA
  case 0x2C: GHOSTTY_KEY_SLASH
  case 0x2F: GHOSTTY_KEY_PERIOD
  case 0x32: GHOSTTY_KEY_BACKQUOTE
  // Functional keys
  case 0x24: GHOSTTY_KEY_ENTER
  case 0x30: GHOSTTY_KEY_TAB
  case 0x31: GHOSTTY_KEY_SPACE
  case 0x33: GHOSTTY_KEY_BACKSPACE
  case 0x35: GHOSTTY_KEY_ESCAPE
  case 0x75: GHOSTTY_KEY_DELETE
  // Modifier keys
  case 0x37: GHOSTTY_KEY_META_LEFT
  case 0x36: GHOSTTY_KEY_META_RIGHT
  case 0x38: GHOSTTY_KEY_SHIFT_LEFT
  case 0x3C: GHOSTTY_KEY_SHIFT_RIGHT
  case 0x39: GHOSTTY_KEY_CAPS_LOCK
  case 0x3A: GHOSTTY_KEY_ALT_LEFT
  case 0x3D: GHOSTTY_KEY_ALT_RIGHT
  case 0x3B: GHOSTTY_KEY_CONTROL_LEFT
  case 0x3E: GHOSTTY_KEY_CONTROL_RIGHT
  case 0x3F: GHOSTTY_KEY_FN
  // Navigation
  case 0x73: GHOSTTY_KEY_HOME
  case 0x77: GHOSTTY_KEY_END
  case 0x74: GHOSTTY_KEY_PAGE_UP
  case 0x79: GHOSTTY_KEY_PAGE_DOWN
  case 0x7B: GHOSTTY_KEY_ARROW_LEFT
  case 0x7C: GHOSTTY_KEY_ARROW_RIGHT
  case 0x7D: GHOSTTY_KEY_ARROW_DOWN
  case 0x7E: GHOSTTY_KEY_ARROW_UP
  // Function keys
  case 0x7A: GHOSTTY_KEY_F1
  case 0x78: GHOSTTY_KEY_F2
  case 0x63: GHOSTTY_KEY_F3
  case 0x76: GHOSTTY_KEY_F4
  case 0x60: GHOSTTY_KEY_F5
  case 0x61: GHOSTTY_KEY_F6
  case 0x62: GHOSTTY_KEY_F7
  case 0x64: GHOSTTY_KEY_F8
  case 0x65: GHOSTTY_KEY_F9
  case 0x6D: GHOSTTY_KEY_F10
  case 0x67: GHOSTTY_KEY_F11
  case 0x6F: GHOSTTY_KEY_F12
  case 0x69: GHOSTTY_KEY_F13
  case 0x6B: GHOSTTY_KEY_F14
  case 0x71: GHOSTTY_KEY_F15
  case 0x6A: GHOSTTY_KEY_F16
  case 0x40: GHOSTTY_KEY_F17
  case 0x4F: GHOSTTY_KEY_F18
  case 0x50: GHOSTTY_KEY_F19
  case 0x5A: GHOSTTY_KEY_F20
  // Numpad
  case 0x52: GHOSTTY_KEY_NUMPAD_0
  case 0x53: GHOSTTY_KEY_NUMPAD_1
  case 0x54: GHOSTTY_KEY_NUMPAD_2
  case 0x55: GHOSTTY_KEY_NUMPAD_3
  case 0x56: GHOSTTY_KEY_NUMPAD_4
  case 0x57: GHOSTTY_KEY_NUMPAD_5
  case 0x58: GHOSTTY_KEY_NUMPAD_6
  case 0x59: GHOSTTY_KEY_NUMPAD_7
  case 0x5B: GHOSTTY_KEY_NUMPAD_8
  case 0x5C: GHOSTTY_KEY_NUMPAD_9
  case 0x41: GHOSTTY_KEY_NUMPAD_DECIMAL
  case 0x43: GHOSTTY_KEY_NUMPAD_MULTIPLY
  case 0x45: GHOSTTY_KEY_NUMPAD_ADD
  case 0x47: GHOSTTY_KEY_NUMPAD_CLEAR
  case 0x4B: GHOSTTY_KEY_NUMPAD_DIVIDE
  case 0x4C: GHOSTTY_KEY_NUMPAD_ENTER
  case 0x4E: GHOSTTY_KEY_NUMPAD_SUBTRACT
  case 0x51: GHOSTTY_KEY_NUMPAD_EQUAL
  // JIS
  case 0x5D: GHOSTTY_KEY_INTL_YEN
  case 0x5E: GHOSTTY_KEY_INTL_RO
  default: GHOSTTY_KEY_UNIDENTIFIED
  }
}

extension NSEvent {
  var ghosttyCharacters: String? {
    guard let characters else { return nil }

    if characters.count == 1,
       let scalar = characters.unicodeScalars.first {
      if scalar.value < 0x20 {
        return self.characters(byApplyingModifiers: modifierFlags.subtracting(.control))
      }
      if scalar.value >= 0xF700, scalar.value <= 0xF8FF {
        return nil
      }
    }

    return characters
  }
}

/// macOS の修飾キーフラグを libghostty の修飾キービットマスクに変換する。
/// - Parameter flags: `NSEvent.modifierFlags` の値。
/// - Returns: 対応する `ghostty_input_mods_e`。
func translateModifiers(_ flags: NSEvent.ModifierFlags) -> ghostty_input_mods_e {
  var mods = Int32(GHOSTTY_MODS_NONE.rawValue)
  if flags.contains(.shift) { mods |= Int32(GHOSTTY_MODS_SHIFT.rawValue) }
  if flags.contains(.control) { mods |= Int32(GHOSTTY_MODS_CTRL.rawValue) }
  if flags.contains(.option) { mods |= Int32(GHOSTTY_MODS_ALT.rawValue) }
  if flags.contains(.command) { mods |= Int32(GHOSTTY_MODS_SUPER.rawValue) }
  if flags.contains(.capsLock) { mods |= Int32(GHOSTTY_MODS_CAPS.rawValue) }
  return ghostty_input_mods_e(rawValue: UInt32(mods))
}
