import SwiftUI

struct ModCommands: Commands {
  static let menuTitle = "Mods"
  let library: ModLibrary
  let coordinator: AppCoordinator

  @FocusedValue(\.windowModel)
  private var window: WindowModel?

  var body: some Commands {
    CommandMenu(Self.menuTitle) {
      ForEach(library.keyBindings) { binding in
        Button(binding.title) { binding.deliver(to: coordinator.modelForKeyWindow()) }
          .keyboardShortcut(binding.shortcut.swiftUI)
          .disabled(window == nil)
      }
    }
  }
}
