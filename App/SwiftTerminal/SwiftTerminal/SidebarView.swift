import SwiftUI

struct SidebarView: View {
  @Environment(AppCoordinator.self) private var coordinator
  let model: WindowModel

  var body: some View {
    VStack(alignment: .leading, spacing: 0) {
      ScrollView(.horizontal, showsIndicators: false) {
        VStack(spacing: 2) {
          ForEach(model.sessions) { session in
            TabItemView(
              title: session.title,
              isSelected: model.selectedSessionID == session.id,
              canClose: true,
              onSelect: { model.selectSession(session.id) },
              onClose: { model.closeSession(session.id) }
            )
            .draggable(session.id.uuidString)
            .dropDestination(for: String.self) { items, _ in
              handleDrop(items: items, targetSessionID: session.id)
            }
          }
          Button(action: { model.addSession() }) {
            Image(systemName: "plus")
              .frame(width: 24, height: 24)
          }
          .buttonStyle(.plain)
        }
        .padding(.horizontal, 8)
        .padding(.vertical, 4)
      }
      Divider()
      Spacer()
    }
  }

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

struct TabItemView: View {
  let title: String
  let isSelected: Bool
  let canClose: Bool
  let onSelect: () -> Void
  let onClose: () -> Void

  var body: some View {
    HStack(spacing: 4) {
      Text(title)
        .lineLimit(1)
        .font(.caption)
      if canClose {
        Button(action: onClose) {
          Image(systemName: "xmark")
            .font(.system(size: 8))
        }
        .buttonStyle(.plain)
        .opacity(isSelected ? 1 : 0)
      }
    }
    .padding(.horizontal, 10)
    .padding(.vertical, 5)
    .background(isSelected ? Color.accentColor.opacity(0.2) : Color.clear)
    .clipShape(RoundedRectangle(cornerRadius: 5))
    .contentShape(Rectangle())
    .onTapGesture(perform: onSelect)
  }
}
