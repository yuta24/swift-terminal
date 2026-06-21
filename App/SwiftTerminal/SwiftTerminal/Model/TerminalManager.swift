import Foundation

@Observable
final class TerminalManager {
  private(set) var selectedSessionID: UUID?

  private(set) var sessions: [TerminalSession] = []

  private var nextNumber = 1

  init() {
    addSession()
  }

  func selectSession(_ id: UUID) {
    selectedSessionID = id
  }

  func addSession() {
    let session = TerminalSession(title: "Terminal \(nextNumber)")
    nextNumber += 1
    sessions.append(session)
    selectedSessionID = session.id
  }

  func closeSession(_ id: UUID) {
    guard sessions.count > 1 else { return }
    guard let index = sessions.firstIndex(where: { $0.id == id }) else { return }
    sessions.remove(at: index)
    if selectedSessionID == id {
      selectedSessionID = sessions[min(index, sessions.count - 1)].id
    }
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
}
