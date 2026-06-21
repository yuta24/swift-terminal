import SwiftUI

struct TerminalWindowView: View {
  @Environment(AppCoordinator.self) private var coordinator
  @Environment(\.dismiss) private var dismiss
  let model: WindowModel

  var body: some View {
    NavigationSplitView {
      SidebarView(model: model)
    } detail: {
      TerminalContainerRepresentable(model: model, coordinator: coordinator)
    }
    .navigationTitle(model.activeTitle)
    .focusedSceneValue(\.windowModel, model)
    .onChange(of: model.isEmpty) { _, isEmpty in
      if isEmpty {
        coordinator.removeWindow(model.id)
        dismiss()
      }
    }
    .onDisappear {
      coordinator.removeWindow(model.id)
    }
  }
}
