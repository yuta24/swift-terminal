import Foundation
import Terminal

@Observable
final class AppCoordinator {
  private(set) var windowModels: [UUID: WindowModel] = [:]
  private var sessionNumber = 1

  private var containers: [UUID: WeakRef<TerminalContainerView>] = [:]
  private var pendingTransfers: [UUID: TerminalView] = [:]

  func nextNumber() -> Int {
    defer { sessionNumber += 1 }
    return sessionNumber
  }

  func createWindow() -> WindowModel {
    let model = WindowModel(coordinator: self)
    windowModels[model.id] = model
    return model
  }

  func removeWindow(_ id: UUID) {
    containers.removeValue(forKey: id)
    windowModels.removeValue(forKey: id)
  }

  func windowModel(for id: UUID) -> WindowModel? {
    windowModels[id]
  }

  func windowModel(containingSession sessionID: UUID) -> WindowModel? {
    windowModels.values.first { model in
      model.sessions.contains(where: { $0.id == sessionID })
    }
  }

  func registerContainer(_ container: TerminalContainerView, for windowID: UUID) {
    containers[windowID] = WeakRef(container)
  }

  func consumePendingTransfer(for sessionID: UUID) -> TerminalView? {
    pendingTransfers.removeValue(forKey: sessionID)
  }

  func transferSession(
    _ sessionID: UUID,
    from sourceWindowID: UUID,
    to destWindowID: UUID,
    at index: Int
  ) {
    guard let sourceModel = windowModels[sourceWindowID],
          let destModel = windowModels[destWindowID]
    else { return }

    if let sourceContainer = containers[sourceWindowID]?.value,
       let view = sourceContainer.detachView(for: sessionID) {
      pendingTransfers[sessionID] = view
    }

    var adjustedIndex = index
    if sourceWindowID == destWindowID,
       let sourceIndex = sourceModel.sessions.firstIndex(where: { $0.id == sessionID }),
       sourceIndex < index {
      adjustedIndex -= 1
    }

    guard let session = sourceModel.detachSession(sessionID) else {
      if let view = pendingTransfers.removeValue(forKey: sessionID) {
        view.teardown()
      }
      return
    }

    destModel.attachSession(session, at: adjustedIndex)
  }
}

private final class WeakRef<T: AnyObject> {
  weak var value: T?
  init(_ value: T) { self.value = value }
}
