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
    }
  }
}
