import SwiftUI

struct SidebarView: View {
  let manager: TerminalManager

  var body: some View {
    VStack(alignment: .leading, spacing: 0) {
      ScrollView(.horizontal, showsIndicators: false) {
        VStack(spacing: 2) {
          ForEach(manager.sessions) { session in
            TabItemView(
              title: session.title,
              isSelected: manager.selectedSessionID == session.id,
              canClose: manager.sessions.count > 1,
              onSelect: { manager.selectedSessionID = session.id },
              onClose: { manager.closeSession(session.id) }
            )
          }
          Button(action: { manager.addSession() }) {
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
