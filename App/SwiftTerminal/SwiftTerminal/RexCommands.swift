import SwiftUI

/// Rex 関連のメニュー項目。
struct RexCommands: Commands {
  let coordinator: AppCoordinator

  @FocusedValue(\.windowModel)
  private var focusedWindowModel: WindowModel?

  var body: some Commands {
    CommandGroup(after: .newItem) {
      Button("Open Rex Session…") {
        let model = focusedWindowModel
        let coordinator = coordinator
        Task { @MainActor in
          if let model, let pick = await RexSessionPicker.pick() {
            coordinator.openRexSession(pick.remote, layout: pick.layout, in: model)
          }
        }
      }
      .keyboardShortcut(AppMenuShortcut.openRexSession.shortcut)
      .disabled(focusedWindowModel == nil)

      Button("Undo Close Pane (Rex)") {
        focusedWindowModel?.undoRemoteClose()
      }
      .keyboardShortcut(AppMenuShortcut.undoRexClose.shortcut)
      .disabled(focusedWindowModel?.isSelectedRemote != true)

      Button("Toggle Pane Zoom (Rex)") {
        focusedWindowModel?.toggleRemoteZoom()
      }
      .keyboardShortcut(AppMenuShortcut.toggleRexZoom.shortcut)
      .disabled(focusedWindowModel?.isSelectedRemote != true)
    }
  }
}
