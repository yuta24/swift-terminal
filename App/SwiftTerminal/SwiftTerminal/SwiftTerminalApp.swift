import SwiftUI
import Terminal

@main struct SwiftTerminalApp: App {
  @State
  private var manager = TerminalManager()

  var body: some Scene {
    WindowGroup {
      NavigationSplitView {
        SidebarView(manager: manager)
      } detail: {
        TerminalContainerRepresentable(manager: manager)
      }
    }
    .commands {
      CommandGroup(after: .newItem) {
        Button("New Tab") { manager.addSession() }
          .keyboardShortcut("t", modifiers: .command)
        Divider()
        Button("Show Next Tab") { manager.selectNext() }
          .keyboardShortcut("]", modifiers: [.command, .shift])
        Button("Show Previous Tab") { manager.selectPrevious() }
          .keyboardShortcut("[", modifiers: [.command, .shift])
      }
      CommandGroup(after: .textEditing) {
        Divider()
        Button("Find...") {
          NSApp.sendAction(
            #selector(TerminalView.showSearchBar(_:)), to: nil, from: nil)
        }
        .keyboardShortcut("f", modifiers: .command)
        Button("Find Next") {
          NSApp.sendAction(
            #selector(TerminalView.findNext(_:)), to: nil, from: nil)
        }
        .keyboardShortcut("g", modifiers: .command)
        Button("Find Previous") {
          NSApp.sendAction(
            #selector(TerminalView.findPrevious(_:)), to: nil, from: nil)
        }
        .keyboardShortcut("g", modifiers: [.command, .shift])
      }
    }
  }
}
