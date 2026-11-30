import Mods
import SwiftUI

/// 単一ターミナルウィンドウのルートビュー。
///
/// サイドバーとターミナルコンテナを `NavigationSplitView` で構成し、
/// ウィンドウのライフサイクル管理を行う。
struct TerminalWindowView: View {
  /// このウィンドウに対応するモデル。
  let model: WindowModel
  let modLibrary: ModLibrary

  @Environment(\.coordinator)
  private var coordinator

  @Environment(\.appSettings)
  private var settings

  @Environment(\.dismiss)
  private var dismiss

  private struct ModsConfiguration: Equatable {
    let snapshot: ModLoader.Snapshot?
    let approvals: [String: [String]]
  }

  var body: some View {
    NavigationSplitView {
      SidebarView(model: model)
    } detail: {
      detail
    }
    .overlay {
      ModOverlayView(host: model.modHost)
    }
    .navigationTitle(model.activeTitle)
    .focusedSceneValue(\.windowModel, model)
    .background(
      WindowFrameObserver(
        windowID: model.id,
        coordinator: coordinator
      )
      .frame(width: 0, height: 0)
    )
    .onChange(of: model.isEmpty) { _, isEmpty in
      if isEmpty {
        dismiss()
      }
    }
    .onChange(of: model.structuralVersion) { _, _ in
      coordinator.scheduleSave()
    }
    .onChange(
      of: ModsConfiguration(
        snapshot: settings.loadMods ? modLibrary.snapshot : nil,
        approvals: settings.modExecApprovals
      ),
      initial: true
    ) { _, configuration in
      model.modHost.apply(configuration.snapshot, settings: settings)
    }
    .onDisappear {
      model.modHost.close()
      coordinator.removeWindow(model.id)
      coordinator.scheduleSave()
    }
  }

  private var detail: some View {
    let host = model.modHost
    return VStack(spacing: 0) {
      HStack(spacing: 0) {
        TerminalContainerRepresentable(model: model, coordinator: coordinator, settings: settings)
          .overlay(alignment: .bottom) {
            if let url = model.hoverUrl {
              URLHoverBannerView(url: url)
                .allowsHitTesting(true)
            }
          }
        ModPanelGroup(host: host, placement: .right)
      }
      ModPanelGroup(host: host, placement: .bottom)
    }
    .overlay(alignment: .top) {
      ModToastView(host: host)
    }
  }
}
