import AppKit
import SwiftUI
import Testing

@MainActor
struct ModMenuTests {
  @Test func appMenuEquivalentsIncludeInheritedCommandsAndExcludeMods() {
    let bar = NSMenu()
    let app = NSMenu(title: "App")
    let mods = NSMenu(title: ModCommands.menuTitle)
    for menu in [app, mods] {
      let item = NSMenuItem(title: menu.title, action: nil, keyEquivalent: "")
      item.submenu = menu
      bar.addItem(item)
    }

    app.addItem(NSMenuItem(title: "Quit", action: nil, keyEquivalent: "q"))
    app.addItem(NSMenuItem(title: "Hide", action: nil, keyEquivalent: "H"))
    mods.addItem(NSMenuItem(title: "Open Palette", action: nil, keyEquivalent: "p"))

    let shortcuts = MenuShortcut.installed(in: bar)
    #expect(shortcuts == [MenuShortcut("q"), MenuShortcut("h", [.command, .shift])])
  }

  @Test func onlyTheRootAndItsAttachedSubmenusBelongToTheMenuTree() {
    let bar = NSMenu()
    let edit = NSMenu(title: "Edit")
    let find = NSMenu(title: "Find")
    let contextual = NSMenu(title: "Edit")
    let editItem = NSMenuItem(title: "Edit", action: nil, keyEquivalent: "")
    let findItem = NSMenuItem(title: "Find", action: nil, keyEquivalent: "")
    editItem.submenu = edit
    findItem.submenu = find
    bar.addItem(editItem)
    edit.addItem(findItem)

    #expect(ModLibrary.menuTree(bar, contains: ObjectIdentifier(bar)))
    #expect(ModLibrary.menuTree(bar, contains: ObjectIdentifier(find)))
    #expect(!ModLibrary.menuTree(bar, contains: ObjectIdentifier(contextual)))
    bar.removeItem(editItem)
    #expect(!ModLibrary.menuTree(bar, contains: ObjectIdentifier(find)))
  }

  @Test func overlayKeyRoutingPreservesMenuAndButtonKeys() {
    #expect(ModOverlayKeyAction.resolve(String(KeyEquivalent.escape.character), modifiers: []) == .dismiss)
    #expect(ModOverlayKeyAction.resolve(String(KeyEquivalent.escape.character), modifiers: .command) == .forward)
    #expect(ModOverlayKeyAction.resolve("p", modifiers: [.command, .shift]) == .forward)
    #expect(ModOverlayKeyAction.resolve("c", modifiers: .control) == .consume)
    #expect(ModOverlayKeyAction.resolve("a", modifiers: []) == .consume)
    #expect(ModOverlayKeyAction.resolve(String(KeyEquivalent.upArrow.character), modifiers: []) == .consume)
    #expect(ModOverlayKeyAction.resolve(String(KeyEquivalent.tab.character), modifiers: .shift) == .forward)
    #expect(ModOverlayKeyAction.resolve("\u{19}", modifiers: .shift) == .forward)
    #expect(ModOverlayKeyAction.resolve(String(KeyEquivalent.return.character), modifiers: []) == .forward)
    #expect(ModOverlayKeyAction.resolve(String(KeyEquivalent.space.character), modifiers: []) == .forward)
  }
}
