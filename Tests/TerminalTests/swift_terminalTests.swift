import AppKit
import GhosttyKit
@testable import Terminal
import Testing

// MARK: - translateKeyCode Tests

@Suite("translateKeyCode")
struct TranslateKeyCodeTests {
  @Test("Letters A-Z", arguments: [
    (UInt16(0x00), GHOSTTY_KEY_A),
    (UInt16(0x01), GHOSTTY_KEY_S),
    (UInt16(0x02), GHOSTTY_KEY_D),
    (UInt16(0x03), GHOSTTY_KEY_F),
    (UInt16(0x04), GHOSTTY_KEY_H),
    (UInt16(0x05), GHOSTTY_KEY_G),
    (UInt16(0x06), GHOSTTY_KEY_Z),
    (UInt16(0x07), GHOSTTY_KEY_X),
    (UInt16(0x08), GHOSTTY_KEY_C),
    (UInt16(0x09), GHOSTTY_KEY_V),
    (UInt16(0x0B), GHOSTTY_KEY_B),
    (UInt16(0x0C), GHOSTTY_KEY_Q),
    (UInt16(0x0D), GHOSTTY_KEY_W),
    (UInt16(0x0E), GHOSTTY_KEY_E),
    (UInt16(0x0F), GHOSTTY_KEY_R),
    (UInt16(0x10), GHOSTTY_KEY_Y),
    (UInt16(0x11), GHOSTTY_KEY_T),
    (UInt16(0x1F), GHOSTTY_KEY_O),
    (UInt16(0x20), GHOSTTY_KEY_U),
    (UInt16(0x22), GHOSTTY_KEY_I),
    (UInt16(0x23), GHOSTTY_KEY_P),
    (UInt16(0x25), GHOSTTY_KEY_L),
    (UInt16(0x26), GHOSTTY_KEY_J),
    (UInt16(0x28), GHOSTTY_KEY_K),
    (UInt16(0x2D), GHOSTTY_KEY_N),
    (UInt16(0x2E), GHOSTTY_KEY_M),
  ])
  func letters(keyCode: UInt16, expected: ghostty_input_key_e) {
    #expect(translateKeyCode(keyCode) == expected)
  }

  @Test("Digits 0-9", arguments: [
    (UInt16(0x12), GHOSTTY_KEY_DIGIT_1),
    (UInt16(0x13), GHOSTTY_KEY_DIGIT_2),
    (UInt16(0x14), GHOSTTY_KEY_DIGIT_3),
    (UInt16(0x15), GHOSTTY_KEY_DIGIT_4),
    (UInt16(0x17), GHOSTTY_KEY_DIGIT_5),
    (UInt16(0x16), GHOSTTY_KEY_DIGIT_6),
    (UInt16(0x1A), GHOSTTY_KEY_DIGIT_7),
    (UInt16(0x1C), GHOSTTY_KEY_DIGIT_8),
    (UInt16(0x19), GHOSTTY_KEY_DIGIT_9),
    (UInt16(0x1D), GHOSTTY_KEY_DIGIT_0),
  ])
  func digits(keyCode: UInt16, expected: ghostty_input_key_e) {
    #expect(translateKeyCode(keyCode) == expected)
  }

  @Test("Punctuation", arguments: [
    (UInt16(0x18), GHOSTTY_KEY_EQUAL),
    (UInt16(0x1B), GHOSTTY_KEY_MINUS),
    (UInt16(0x1E), GHOSTTY_KEY_BRACKET_RIGHT),
    (UInt16(0x21), GHOSTTY_KEY_BRACKET_LEFT),
    (UInt16(0x27), GHOSTTY_KEY_QUOTE),
    (UInt16(0x29), GHOSTTY_KEY_SEMICOLON),
    (UInt16(0x2A), GHOSTTY_KEY_BACKSLASH),
    (UInt16(0x2B), GHOSTTY_KEY_COMMA),
    (UInt16(0x2C), GHOSTTY_KEY_SLASH),
    (UInt16(0x2F), GHOSTTY_KEY_PERIOD),
    (UInt16(0x32), GHOSTTY_KEY_BACKQUOTE),
  ])
  func punctuation(keyCode: UInt16, expected: ghostty_input_key_e) {
    #expect(translateKeyCode(keyCode) == expected)
  }

  @Test("Functional keys", arguments: [
    (UInt16(0x24), GHOSTTY_KEY_ENTER),
    (UInt16(0x30), GHOSTTY_KEY_TAB),
    (UInt16(0x31), GHOSTTY_KEY_SPACE),
    (UInt16(0x33), GHOSTTY_KEY_BACKSPACE),
    (UInt16(0x35), GHOSTTY_KEY_ESCAPE),
    (UInt16(0x75), GHOSTTY_KEY_DELETE),
  ])
  func functionalKeys(keyCode: UInt16, expected: ghostty_input_key_e) {
    #expect(translateKeyCode(keyCode) == expected)
  }

  @Test("Modifier keys", arguments: [
    (UInt16(0x37), GHOSTTY_KEY_META_LEFT),
    (UInt16(0x36), GHOSTTY_KEY_META_RIGHT),
    (UInt16(0x38), GHOSTTY_KEY_SHIFT_LEFT),
    (UInt16(0x3C), GHOSTTY_KEY_SHIFT_RIGHT),
    (UInt16(0x39), GHOSTTY_KEY_CAPS_LOCK),
    (UInt16(0x3A), GHOSTTY_KEY_ALT_LEFT),
    (UInt16(0x3D), GHOSTTY_KEY_ALT_RIGHT),
    (UInt16(0x3B), GHOSTTY_KEY_CONTROL_LEFT),
    (UInt16(0x3E), GHOSTTY_KEY_CONTROL_RIGHT),
    (UInt16(0x3F), GHOSTTY_KEY_FN),
  ])
  func modifierKeys(keyCode: UInt16, expected: ghostty_input_key_e) {
    #expect(translateKeyCode(keyCode) == expected)
  }

  @Test("Navigation keys", arguments: [
    (UInt16(0x73), GHOSTTY_KEY_HOME),
    (UInt16(0x77), GHOSTTY_KEY_END),
    (UInt16(0x74), GHOSTTY_KEY_PAGE_UP),
    (UInt16(0x79), GHOSTTY_KEY_PAGE_DOWN),
    (UInt16(0x7B), GHOSTTY_KEY_ARROW_LEFT),
    (UInt16(0x7C), GHOSTTY_KEY_ARROW_RIGHT),
    (UInt16(0x7D), GHOSTTY_KEY_ARROW_DOWN),
    (UInt16(0x7E), GHOSTTY_KEY_ARROW_UP),
  ])
  func navigationKeys(keyCode: UInt16, expected: ghostty_input_key_e) {
    #expect(translateKeyCode(keyCode) == expected)
  }

  @Test("Function keys F1-F20", arguments: [
    (UInt16(0x7A), GHOSTTY_KEY_F1),
    (UInt16(0x78), GHOSTTY_KEY_F2),
    (UInt16(0x63), GHOSTTY_KEY_F3),
    (UInt16(0x76), GHOSTTY_KEY_F4),
    (UInt16(0x60), GHOSTTY_KEY_F5),
    (UInt16(0x61), GHOSTTY_KEY_F6),
    (UInt16(0x62), GHOSTTY_KEY_F7),
    (UInt16(0x64), GHOSTTY_KEY_F8),
    (UInt16(0x65), GHOSTTY_KEY_F9),
    (UInt16(0x6D), GHOSTTY_KEY_F10),
    (UInt16(0x67), GHOSTTY_KEY_F11),
    (UInt16(0x6F), GHOSTTY_KEY_F12),
    (UInt16(0x69), GHOSTTY_KEY_F13),
    (UInt16(0x6B), GHOSTTY_KEY_F14),
    (UInt16(0x71), GHOSTTY_KEY_F15),
    (UInt16(0x6A), GHOSTTY_KEY_F16),
    (UInt16(0x40), GHOSTTY_KEY_F17),
    (UInt16(0x4F), GHOSTTY_KEY_F18),
    (UInt16(0x50), GHOSTTY_KEY_F19),
    (UInt16(0x5A), GHOSTTY_KEY_F20),
  ])
  func functionKeys(keyCode: UInt16, expected: ghostty_input_key_e) {
    #expect(translateKeyCode(keyCode) == expected)
  }

  @Test("Numpad keys", arguments: [
    (UInt16(0x52), GHOSTTY_KEY_NUMPAD_0),
    (UInt16(0x53), GHOSTTY_KEY_NUMPAD_1),
    (UInt16(0x54), GHOSTTY_KEY_NUMPAD_2),
    (UInt16(0x55), GHOSTTY_KEY_NUMPAD_3),
    (UInt16(0x56), GHOSTTY_KEY_NUMPAD_4),
    (UInt16(0x57), GHOSTTY_KEY_NUMPAD_5),
    (UInt16(0x58), GHOSTTY_KEY_NUMPAD_6),
    (UInt16(0x59), GHOSTTY_KEY_NUMPAD_7),
    (UInt16(0x5B), GHOSTTY_KEY_NUMPAD_8),
    (UInt16(0x5C), GHOSTTY_KEY_NUMPAD_9),
    (UInt16(0x41), GHOSTTY_KEY_NUMPAD_DECIMAL),
    (UInt16(0x43), GHOSTTY_KEY_NUMPAD_MULTIPLY),
    (UInt16(0x45), GHOSTTY_KEY_NUMPAD_ADD),
    (UInt16(0x47), GHOSTTY_KEY_NUMPAD_CLEAR),
    (UInt16(0x4B), GHOSTTY_KEY_NUMPAD_DIVIDE),
    (UInt16(0x4C), GHOSTTY_KEY_NUMPAD_ENTER),
    (UInt16(0x4E), GHOSTTY_KEY_NUMPAD_SUBTRACT),
    (UInt16(0x51), GHOSTTY_KEY_NUMPAD_EQUAL),
  ])
  func numpadKeys(keyCode: UInt16, expected: ghostty_input_key_e) {
    #expect(translateKeyCode(keyCode) == expected)
  }

  @Test("JIS keys")
  func jisKeys() {
    #expect(translateKeyCode(0x5D) == GHOSTTY_KEY_INTL_YEN)
    #expect(translateKeyCode(0x5E) == GHOSTTY_KEY_INTL_RO)
  }

  @Test("Unknown key code returns UNIDENTIFIED")
  func unknownKeyCode() {
    #expect(translateKeyCode(0xFF) == GHOSTTY_KEY_UNIDENTIFIED)
    #expect(translateKeyCode(0x0A) == GHOSTTY_KEY_UNIDENTIFIED)
  }
}

// MARK: - translateModifiers Tests

@Suite("translateModifiers")
struct TranslateModifiersTests {
  @Test("No modifiers")
  func noModifiers() {
    let result = translateModifiers(NSEvent.ModifierFlags())
    #expect(result == GHOSTTY_MODS_NONE)
  }

  @Test("Single modifier: shift")
  func shiftOnly() {
    let result = translateModifiers(.shift)
    #expect(result.rawValue & GHOSTTY_MODS_SHIFT.rawValue != 0)
  }

  @Test("Single modifier: control")
  func controlOnly() {
    let result = translateModifiers(.control)
    #expect(result.rawValue & GHOSTTY_MODS_CTRL.rawValue != 0)
  }

  @Test("Single modifier: option")
  func optionOnly() {
    let result = translateModifiers(.option)
    #expect(result.rawValue & GHOSTTY_MODS_ALT.rawValue != 0)
  }

  @Test("Single modifier: command")
  func commandOnly() {
    let result = translateModifiers(.command)
    #expect(result.rawValue & GHOSTTY_MODS_SUPER.rawValue != 0)
  }

  @Test("Single modifier: capsLock")
  func capsLockOnly() {
    let result = translateModifiers(.capsLock)
    #expect(result.rawValue & GHOSTTY_MODS_CAPS.rawValue != 0)
  }

  @Test("Combined modifiers: shift + command")
  func shiftCommand() {
    let result = translateModifiers([.shift, .command])
    #expect(result.rawValue & GHOSTTY_MODS_SHIFT.rawValue != 0)
    #expect(result.rawValue & GHOSTTY_MODS_SUPER.rawValue != 0)
    #expect(result.rawValue & GHOSTTY_MODS_CTRL.rawValue == 0)
    #expect(result.rawValue & GHOSTTY_MODS_ALT.rawValue == 0)
  }

  @Test("Combined modifiers: control + option + shift")
  func controlOptionShift() {
    let result = translateModifiers([.control, .option, .shift])
    #expect(result.rawValue & GHOSTTY_MODS_SHIFT.rawValue != 0)
    #expect(result.rawValue & GHOSTTY_MODS_CTRL.rawValue != 0)
    #expect(result.rawValue & GHOSTTY_MODS_ALT.rawValue != 0)
    #expect(result.rawValue & GHOSTTY_MODS_SUPER.rawValue == 0)
  }

  @Test("All modifiers combined")
  func allModifiers() {
    let result = translateModifiers([.shift, .control, .option, .command, .capsLock])
    #expect(result.rawValue & GHOSTTY_MODS_SHIFT.rawValue != 0)
    #expect(result.rawValue & GHOSTTY_MODS_CTRL.rawValue != 0)
    #expect(result.rawValue & GHOSTTY_MODS_ALT.rawValue != 0)
    #expect(result.rawValue & GHOSTTY_MODS_SUPER.rawValue != 0)
    #expect(result.rawValue & GHOSTTY_MODS_CAPS.rawValue != 0)
  }
}

// MARK: - SearchBarView.updateResults Tests

@Suite("SearchBarView result formatting")
@MainActor
struct SearchBarResultsTests {
  @Test("Shows selected/total when both provided")
  func selectedAndTotal() {
    let bar = SearchBarView()
    bar.updateResults(total: 10, selected: 2)
    #expect(bar.resultLabelValue == "3/10")
  }

  @Test("Shows -/total when only total provided")
  func totalOnly() {
    let bar = SearchBarView()
    bar.updateResults(total: 5, selected: nil)
    #expect(bar.resultLabelValue == "-/5")
  }

  @Test("Shows empty string when no results")
  func noResults() {
    let bar = SearchBarView()
    bar.updateResults(total: nil, selected: nil)
    #expect(bar.resultLabelValue == "")
  }

  @Test("Selected index is 0-based, displayed as 1-based")
  func zeroBased() {
    let bar = SearchBarView()
    bar.updateResults(total: 3, selected: 0)
    #expect(bar.resultLabelValue == "1/3")
  }
}

// MARK: - Performance Tests

@Suite("Performance")
struct PerformanceTests {
  @Test("translateKeyCode: 100k lookups under 100ms")
  func keyCodePerformance() {
    let keyCodes: [UInt16] = [
      0x00, 0x01, 0x02, 0x03, 0x04, 0x05, 0x06, 0x07,
      0x12, 0x13, 0x14, 0x24, 0x30, 0x31, 0x33, 0x35,
      0x7A, 0x78, 0x63, 0x7B, 0x7C, 0x7D, 0x7E, 0xFF,
    ]
    let iterations = 100_000
    let clock = ContinuousClock()
    var accumulator: UInt32 = 0

    let elapsed = clock.measure {
      for i in 0 ..< iterations {
        accumulator &+= translateKeyCode(keyCodes[i % keyCodes.count]).rawValue
      }
    }

    #expect(accumulator > 0)
    #expect(elapsed < .milliseconds(100), "100k lookups took \(elapsed)")
  }

  @Test("translateModifiers: 100k conversions under 100ms")
  func modifiersPerformance() {
    let flagSets: [NSEvent.ModifierFlags] = [
      [],
      .shift,
      .control,
      .option,
      .command,
      [.shift, .command],
      [.control, .option, .shift],
      [.shift, .control, .option, .command, .capsLock],
    ]
    let iterations = 100_000
    let clock = ContinuousClock()
    var accumulator: UInt32 = 0

    let elapsed = clock.measure {
      for i in 0 ..< iterations {
        accumulator &+= translateModifiers(flagSets[i % flagSets.count]).rawValue
      }
    }

    #expect(accumulator > 0)
    #expect(elapsed < .milliseconds(100), "100k conversions took \(elapsed)")
  }
}
