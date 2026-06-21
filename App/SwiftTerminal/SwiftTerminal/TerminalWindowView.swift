import SwiftUI

/// 単一ターミナルウィンドウのルートビュー。
///
/// サイドバーとターミナルコンテナを `NavigationSplitView` で構成し、
/// ウィンドウのライフサイクル管理を行う。
struct TerminalWindowView: View {
  @Environment(AppCoordinator.self) private var coordinator
  @Environment(\.dismiss) private var dismiss
  /// このウィンドウに対応するモデル。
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
