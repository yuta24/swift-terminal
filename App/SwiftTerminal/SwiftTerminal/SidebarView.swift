import SwiftUI

/// ウィンドウ左側のタブ一覧サイドバー。
///
/// セッションをタブとして縦に並べ、ドラッグ&ドロップによる
/// ウィンドウ間のタブ移動をサポートする。
struct SidebarView: View {
  /// 表示対象のウィンドウモデル。
  let model: WindowModel

  @Environment(AppCoordinator.self)
  private var coordinator

  var body: some View {
    VStack(alignment: .leading, spacing: 0) {
      ScrollView(.vertical, showsIndicators: false) {
        VStack(spacing: 2) {
          ForEach(model.sessions) { session in
            TabItemView(
              title: session.title,
              isSelected: model.selectedSessionID == session.id,
              onSelect: { model.selectSession(session.id) },
              onClose: { model.closeSession(session.id) }
            )
            .draggable(session.id.uuidString)
            .dropDestination(for: String.self) { items, _ in
              handleDrop(items: items, targetSessionID: session.id)
            }
          }
        }
        .frame(maxWidth: .infinity)
        .padding(.horizontal, 8)
        .padding(.vertical, 4)
      }
      Spacer()
    }
  }

  /// ドロップされたセッションをターゲット位置に転送する。
  private func handleDrop(items: [String], targetSessionID: UUID) -> Bool {
    guard let uuidString = items.first,
          let draggedSessionID = UUID(uuidString: uuidString),
          draggedSessionID != targetSessionID
    else { return false }

    let targetIndex = model.sessions.firstIndex(where: { $0.id == targetSessionID })
      ?? model.sessions.count

    guard let sourceModel = coordinator.windowModel(containingSession: draggedSessionID)
    else { return false }

    coordinator.transferSession(
      draggedSessionID,
      from: sourceModel.id,
      to: model.id,
      at: targetIndex
    )
    return true
  }
}

/// サイドバー内の個々のタブアイテム。
struct TabItemView: View {
  /// タブに表示するタイトル。
  let title: String
  /// 選択状態かどうか。
  let isSelected: Bool
  /// タブが選択されたときのアクション。
  let onSelect: () -> Void
  /// タブが閉じられたときのアクション。
  let onClose: () -> Void

  var body: some View {
    HStack(spacing: 4) {
      Text(title)
        .lineLimit(1)
        .font(.caption)

      Spacer()

      Button(action: onClose) {
        Image(systemName: "xmark")
          .font(.system(size: 8))
      }
      .buttonStyle(.plain)
      .opacity(isSelected ? 1 : 0)
    }
    .frame(maxWidth: .infinity)
    .padding(.horizontal, 10)
    .padding(.vertical, 5)
    .background(isSelected ? Color.accentColor.opacity(0.2) : Color.clear)
    .clipShape(RoundedRectangle(cornerRadius: 5))
    .contentShape(Rectangle())
    .onTapGesture(perform: onSelect)
  }
}
