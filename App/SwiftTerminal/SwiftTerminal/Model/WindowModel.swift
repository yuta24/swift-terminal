import Foundation

@Observable
final class WindowModel: Identifiable {
  let id: UUID
  private(set) var selectedSessionID: UUID?
  private(set) var sessions: [TerminalSession] = []
  private weak var coordinator: AppCoordinator?

  init(id: UUID = UUID(), coordinator: AppCoordinator) {
    self.id = id
    self.coordinator = coordinator
    addSession()
  }

  var isEmpty: Bool {
    sessions.isEmpty
  }

  var activeTitle: String {
    guard let selectedSessionID,
          let session = sessions.first(where: { $0.id == selectedSessionID })
    else { return "Terminal" }
    return session.title
  }

  func selectSession(_ id: UUID) {
    selectedSessionID = id
  }

  func addSession() {
    let number = coordinator?.nextNumber() ?? 1
    let session = TerminalSession(title: "Terminal \(number)")
    sessions.append(session)
    selectedSessionID = session.id
  }

  func closeSession(_ id: UUID) {
    guard let index = sessions.firstIndex(where: { $0.id == id }) else { return }
    sessions.remove(at: index)
    fixupSelection(afterRemovalOf: id, at: index)
  }

  func selectNext() {
    guard let id = selectedSessionID,
          let index = sessions.firstIndex(where: { $0.id == id }) else { return }
    selectedSessionID = sessions[(index + 1) % sessions.count].id
  }

  func selectPrevious() {
    guard let id = selectedSessionID,
          let index = sessions.firstIndex(where: { $0.id == id }) else { return }
    selectedSessionID = sessions[(index - 1 + sessions.count) % sessions.count].id
  }

  func updateTitle(_ title: String, for sessionID: UUID) {
    guard let index = sessions.firstIndex(where: { $0.id == sessionID }) else { return }
    sessions[index].title = title
  }

  func detachSession(_ id: UUID) -> TerminalSession? {
    guard let index = sessions.firstIndex(where: { $0.id == id }) else { return nil }
    let session = sessions.remove(at: index)
    fixupSelection(afterRemovalOf: id, at: index)
    return session
  }

  func attachSession(_ session: TerminalSession, at index: Int? = nil) {
    let insertIndex = min(index ?? sessions.count, sessions.count)
    sessions.insert(session, at: insertIndex)
    selectedSessionID = session.id
  }

  private func fixupSelection(afterRemovalOf id: UUID, at removedIndex: Int) {
    guard selectedSessionID == id else { return }
    if sessions.isEmpty {
      selectedSessionID = nil
    } else {
      selectedSessionID = sessions[min(removedIndex, sessions.count - 1)].id
    }
  }
}
