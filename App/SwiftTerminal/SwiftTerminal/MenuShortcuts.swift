import AppKit
import Mods
import SwiftUI

struct MenuShortcut: Hashable {
  let key: KeyEquivalent
  let modifiers: Set<ModShortcut.Modifier>

  init(_ key: KeyEquivalent, _ modifiers: Set<ModShortcut.Modifier> = [.command]) {
    self.key = key
    self.modifiers = modifiers
  }

  init(_ shortcut: ModShortcut) {
    let key: KeyEquivalent = switch shortcut.key {
    case "space": .space
    case "return": .return
    case "escape": .escape
    case "up": .upArrow
    case "down": .downArrow
    case "left": .leftArrow
    case "right": .rightArrow
    case let key where key.count == 1: KeyEquivalent(Character(key))
    default:
      // The manifest accepts f1 through f12, which AppKit encodes contiguously.
      KeyEquivalent(Character(UnicodeScalar(NSF1FunctionKey + Int(shortcut.key.dropFirst())! - 1)!))
    }
    self.init(key, shortcut.modifiers)
  }

  private init?(_ item: NSMenuItem) {
    let equivalent = item.keyEquivalent
    guard equivalent.count == 1 else { return nil }
    let flags = item.keyEquivalentModifierMask
    var modifiers: Set<ModShortcut.Modifier> = []
    if flags.contains(.command) { modifiers.insert(.command) }
    if flags.contains(.option) { modifiers.insert(.option) }
    if flags.contains(.control) { modifiers.insert(.control) }
    let lowercase = equivalent.lowercased()
    let key = lowercase.count == 1 ? lowercase : equivalent
    if flags.contains(.shift) || key != equivalent { modifiers.insert(.shift) }
    self.init(KeyEquivalent(Character(key)), modifiers)
  }

  var swiftUI: KeyboardShortcut {
    var flags: EventModifiers = []
    if modifiers.contains(.command) { flags.insert(.command) }
    if modifiers.contains(.shift) { flags.insert(.shift) }
    if modifiers.contains(.option) { flags.insert(.option) }
    if modifiers.contains(.control) { flags.insert(.control) }
    return KeyboardShortcut(key, modifiers: flags)
  }

  /// The system and SwiftUI supply additional commands, including Settings and Quit.
  static func installed(in menu: NSMenu) -> Set<Self> {
    var shortcuts: Set<Self> = []
    for item in menu.items {
      if let submenu = item.submenu {
        if item.title != ModCommands.menuTitle, submenu.title != ModCommands.menuTitle {
          shortcuts.formUnion(installed(in: submenu))
        }
      } else if let shortcut = Self(item) {
        shortcuts.insert(shortcut)
      }
    }
    return shortcuts
  }
}

/// The declarations used by the app's explicit menu items and by Mods conflict resolution.
enum AppMenuShortcut: CaseIterable {
  case newWindow, newTab, closeTab, nextTab, previousTab
  case splitRight, splitDown, focusLeft, focusRight, focusUp, focusDown
  case copy, paste, selectAll, zoomIn, zoomOut, actualSize, find, findNext, findPrevious
  case openRexSession, undoRexClose, toggleRexZoom

  var value: MenuShortcut {
    switch self {
    case .newWindow: MenuShortcut("n")
    case .newTab: MenuShortcut("t")
    case .closeTab: MenuShortcut("w")
    case .nextTab: MenuShortcut("]", [.command, .shift])
    case .previousTab: MenuShortcut("[", [.command, .shift])
    case .splitRight: MenuShortcut("d")
    case .splitDown: MenuShortcut("d", [.command, .shift])
    case .focusLeft: MenuShortcut(.leftArrow, [.command, .option])
    case .focusRight: MenuShortcut(.rightArrow, [.command, .option])
    case .focusUp: MenuShortcut(.upArrow, [.command, .option])
    case .focusDown: MenuShortcut(.downArrow, [.command, .option])
    case .copy: MenuShortcut("c")
    case .paste: MenuShortcut("v")
    case .selectAll: MenuShortcut("a")
    case .zoomIn: MenuShortcut("+")
    case .zoomOut: MenuShortcut("-")
    case .actualSize: MenuShortcut("0")
    case .find: MenuShortcut("f")
    case .findNext: MenuShortcut("g")
    case .findPrevious: MenuShortcut("g", [.command, .shift])
    case .openRexSession: MenuShortcut("o", [.command, .shift])
    case .undoRexClose: MenuShortcut("t", [.command, .shift])
    case .toggleRexZoom: MenuShortcut(.return, [.command, .shift])
    }
  }

  var shortcut: KeyboardShortcut {
    value.swiftUI
  }
}
