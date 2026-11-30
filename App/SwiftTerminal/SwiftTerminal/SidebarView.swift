import SwiftUI
import TerminalSession

/// ウィンドウ左側のタブ一覧サイドバー。
///
/// セッションをタブとして縦に並べ、ドラッグ&ドロップによる
/// タブの並び替えおよびウィンドウ間のタブ移動をサポートする。
struct SidebarView: View {
  /// 表示対象のウィンドウモデル。
  let model: WindowModel

  @Environment(\.coordinator)
  private var coordinator

  @State private var dropTarget: DropTarget?

  enum DropTarget: Equatable {
    case tab(UUID)
    case pane(tab: UUID, leaf: UUID)
    case tail

    func insertionIndex(in sessions: [TerminalSession]) -> Int {
      switch self {
      case let .tab(id):
        sessions.firstIndex { $0.id == id } ?? sessions.count
      case let .pane(tab, _):
        sessions.firstIndex { $0.id == tab }.map { $0 + 1 } ?? sessions.count
      case .tail:
        sessions.count
      }
    }
  }

  var body: some View {
    VStack(alignment: .leading, spacing: 0) {
      ScrollView(.vertical, showsIndicators: false) {
        VStack(spacing: 2) {
          ForEach(model.sessions) { session in
            tabRows(for: session)
          }

          // 末尾へのドロップ領域
          acceptingTabDrops(on: .tail) {
            Color.clear
              .frame(height: 20)
              .overlay(alignment: .top) {
                if dropTarget == .tail {
                  DropIndicatorView().offset(y: -3)
                }
              }
          }
        }
        .frame(maxWidth: .infinity)
        .padding(.horizontal, 8)
        .padding(.vertical, 4)
      }
      Spacer()
    }
    .onChange(of: model.sidebarCollapsedSessionIDs) { _, _ in
      coordinator.scheduleSave()
    }
  }

  @ViewBuilder
  private func tabRows(for session: TerminalSession) -> some View {
    let tab = model.sidebarTab(for: session.id)
    acceptingTabDrops(on: .tab(session.id)) {
      TabItemView(
        title: session.title,
        isSelected: model.selectedSessionID == session.id,
        hasBell: model.bellSessionIDs.contains(session.id),
        status: tab.status,
        isExpanded: tab.isExpanded,
        onToggle: { model.toggleSidebarPanes(for: session.id) },
        onSelect: { model.selectSession(session.id) },
        onClose: { model.closeSession(session.id) }
      )
      .overlay(alignment: .top) {
        if dropTarget == .tab(session.id) {
          DropIndicatorView().offset(y: -3)
        }
      }
      .draggable(session.id.uuidString)
    }

    ForEach(tab.panes) { pane in
      acceptingTabDrops(on: .pane(tab: session.id, leaf: pane.id)) {
        PaneItemView(pane: pane, onSelect: { model.selectPane(pane.id) })
          .overlay(alignment: .bottom) {
            if pane.id == tab.panes.last?.id, case let .pane(parent, _) = dropTarget, parent == session.id {
              DropIndicatorView().offset(y: 3)
            }
          }
      }
    }
  }

  private func acceptingTabDrops(
    on target: DropTarget, @ViewBuilder content: () -> some View
  ) -> some View {
    content()
      .dropDestination(for: String.self) { items, _ in
        dropTarget = nil
        return handleDrop(items: items, targetIndex: target.insertionIndex(in: model.sessions))
      } isTargeted: { isTargeted in
        if isTargeted {
          dropTarget = target
        } else if dropTarget == target {
          dropTarget = nil
        }
      }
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
    .allowsHitTesting(false)
  }
}

/// サイドバー内の個々のタブアイテム。
private struct TabItemView: View {
  /// タブに表示するタイトル。
  let title: String
  /// 選択状態かどうか。
  let isSelected: Bool
  /// ベルが鳴ったかどうか。
  let hasBell: Bool
  let status: ProgramStatusRecords.Record?
  let isExpanded: Bool?
  let onToggle: () -> Void
  /// タブが選択されたときのアクション。
  let onSelect: () -> Void
  /// タブが閉じられたときのアクション。
  let onClose: () -> Void

  var body: some View {
    HStack(spacing: 4) {
      if let isExpanded {
        Button(action: onToggle) {
          Image(systemName: isExpanded ? "chevron.down" : "chevron.right")
            .font(.system(size: 8, weight: .semibold))
            .foregroundStyle(.secondary)
            .frame(width: 12)
            .padding(.vertical, 5)
            .padding(.leading, 10)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(isExpanded ? "Collapse panes" : "Expand panes")
      }
      titleAndClose
    }
    .background(isSelected ? Color.accentColor.opacity(0.2) : Color.clear)
    .clipShape(RoundedRectangle(cornerRadius: 5))
  }

  private var titleAndClose: some View {
    HStack(spacing: 4) {
      if let status {
        SidebarStatusIcon(status: status)
          .help(Text(verbatim: status.sidebarHelp))
      }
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
    .padding(.leading, isExpanded == nil ? 10 : 0)
    .padding(.trailing, 10)
    .padding(.vertical, 5)
    .contentShape(Rectangle())
    .onTapGesture(perform: onSelect)
  }
}

private struct PaneItemView: View {
  let pane: SidebarTab.Pane
  let onSelect: () -> Void

  var body: some View {
    Button(action: onSelect) {
      HStack(spacing: 4) {
        ZStack {
          if let status = pane.status {
            SidebarStatusIcon(status: status)
          }
        }
        .frame(width: 12)
        Text(pane.title)
          .lineLimit(1)
        if pane.isFocused {
          Circle()
            .fill(Color.accentColor)
            .frame(width: 4, height: 4)
            .accessibilityLabel("Focused pane")
        }
        Spacer(minLength: 0)
      }
      .font(.caption)
      .padding(.leading, 26)
      .padding(.trailing, 10)
      .padding(.vertical, 3)
      .contentShape(Rectangle())
    }
    .buttonStyle(.plain)
    .help(Text(verbatim: pane.status?.sidebarHelp ?? ""))
  }
}

private struct SidebarStatusIcon: View {
  let status: ProgramStatusRecords.Record

  var body: some View {
    Group {
      switch status.state {
      case .idle:
        EmptyView()
      case .blocked:
        Image(systemName: blockedSymbol)
          .foregroundStyle(.orange)
          .accessibilityLabel("Blocked")
      case .error:
        Image(systemName: "exclamationmark.octagon.fill")
          .foregroundStyle(.red)
          .accessibilityLabel("Error")
      case .working:
        if let progress = status.progress {
          ZStack {
            Circle().strokeBorder(.quaternary, lineWidth: 1.5)
            Circle()
              .trim(from: 0, to: CGFloat(progress) / 100)
              .stroke(Color.accentColor, style: StrokeStyle(lineWidth: 1.5, lineCap: .round))
              .rotationEffect(.degrees(-90))
              .padding(0.75)
          }
          .accessibilityLabel("Working")
          .accessibilityValue((Double(progress) / 100).formatted(.percent))
        } else {
          ProgressView()
            .progressViewStyle(.circular)
            .controlSize(.mini)
            .accessibilityLabel("Working")
        }
      case .done:
        Image(systemName: "checkmark")
          .foregroundStyle(.green)
          .accessibilityLabel("Done")
      }
    }
    .font(.system(size: 10, weight: .semibold))
    .frame(width: 12, height: 12)
  }

  private var blockedSymbol: String {
    switch status.kind {
    case .permission: "hand.raised.fill"
    case .question: "questionmark.circle.fill"
    case .auth: "lock.fill"
    case nil: "exclamationmark.circle.fill"
    }
  }
}

extension ProgramStatusRecords.Record {
  fileprivate var sidebarHelp: String {
    [app, title, message].compactMap(\.self).joined(separator: "\n")
  }
}
