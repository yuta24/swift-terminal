import SwiftUI

/// 単一ターミナルウィンドウのルートビュー。
///
/// サイドバーとターミナルコンテナを `NavigationSplitView` で構成し、
/// ウィンドウのライフサイクル管理を行う。
struct TerminalWindowView: View {
  /// このウィンドウに対応するモデル。
  let model: WindowModel

  @Environment(\.coordinator)
  private var coordinator

  @Environment(\.dismiss)
  private var dismiss

  var body: some View {
    NavigationSplitView {
      SidebarView(model: model)
    } detail: {
      TerminalContainerRepresentable(model: model, coordinator: coordinator)
        .overlay(alignment: .bottom) {
          if let url = model.hoverUrl {
            URLHoverBannerView(url: url)
              .allowsHitTesting(true)
          }
        }
    }
    .navigationTitle(model.activeTitle)
    .focusedSceneValue(\.windowModel, model)
    .onChange(of: model.isEmpty) { _, isEmpty in
      if isEmpty {
        dismiss()
      }
    }
    .onDisappear {
      coordinator.removeWindow(model.id)
    }
  }
}
