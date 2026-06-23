import SwiftUI

/// ウィンドウ左側のタブ一覧サイドバー。
///
/// セッションをタブとして縦に並べ、ドラッグ&ドロップによる
/// タブの並び替えおよびウィンドウ間のタブ移動をサポートする。
struct SidebarView: View {
  /// 表示対象のウィンドウモデル。
  let model: WindowModel

  @Environment(\.coordinator)
  private var coordinator

  /// ドロップインジケーターの表示対象セッション ID。
  /// `nil` のとき末尾領域がターゲット。
  @State private var dropTargetID: UUID?
  @State private var isDropTargetingTail = false

  var body: some View {
    VStack(alignment: .leading, spacing: 0) {
      ScrollView(.vertical, showsIndicators: false) {
        VStack(spacing: 2) {
          ForEach(model.sessions) { session in
            TabItemView(
              title: session.title,
              isSelected: model.selectedSessionID == session.id,
              hasBell: model.bellSessionIDs.contains(session.id),
              onSelect: { model.selectSession(session.id) },
              onClose: { model.closeSession(session.id) }
            )
            .overlay(alignment: .top) {
              if dropTargetID == session.id {
                DropIndicatorView()
              }
            }
            .draggable(session.id.uuidString)
            .dropDestination(for: String.self) { items, _ in
              dropTargetID = nil
              return handleDrop(items: items, targetIndex: indexOfSession(session.id))
            } isTargeted: { isTargeted in
              if isTargeted {
                dropTargetID = session.id
              } else if dropTargetID == session.id {
                dropTargetID = nil
              }
            }
          }

          // 末尾へのドロップ領域
          Color.clear
            .frame(height: 20)
            .overlay(alignment: .top) {
              if isDropTargetingTail {
                DropIndicatorView()
              }
            }
            .dropDestination(for: String.self) { items, _ in
              isDropTargetingTail = false
              return handleDrop(items: items, targetIndex: model.sessions.count)
            } isTargeted: { isTargeted in
              isDropTargetingTail = isTargeted
            }
        }
        .frame(maxWidth: .infinity)
        .padding(.horizontal, 8)
        .padding(.vertical, 4)
      }
      Spacer()
    }
  }

  private func indexOfSession(_ id: UUID) -> Int {
    model.sessions.firstIndex(where: { $0.id == id }) ?? model.sessions.count
  }

  /// ドロップされたセッションをターゲット位置に移動または転送する。
  private func handleDrop(items: [String], targetIndex: Int) -> Bool {
    guard let uuidString = items.first,
          let draggedSessionID = UUID(uuidString: uuidString)
    else { return false }

    if model.sessions.contains(where: { $0.id == draggedSessionID }) {
      model.moveSession(draggedSessionID, toIndex: targetIndex)
      model.selectSession(draggedSessionID)
      return true
    }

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

/// ドロップ位置を示すインジケーター。
private struct DropIndicatorView: View {
  var body: some View {
    HStack(spacing: 0) {
      Circle()
        .frame(width: 5, height: 5)
      Rectangle()
        .frame(height: 2)
    }
    .foregroundStyle(Color.accentColor)
    .offset(y: -3)
  }
}

/// サイドバー内の個々のタブアイテム。
struct TabItemView: View {
  /// タブに表示するタイトル。
  let title: String
  /// 選択状態かどうか。
  let isSelected: Bool
  /// ベルが鳴ったかどうか。
  let hasBell: Bool
  /// タブが選択されたときのアクション。
  let onSelect: () -> Void
  /// タブが閉じられたときのアクション。
  let onClose: () -> Void

  var body: some View {
    HStack(spacing: 4) {
      if hasBell {
        Image(systemName: "bell.fill")
          .font(.system(size: 9))
          .foregroundStyle(.yellow)
      }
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
