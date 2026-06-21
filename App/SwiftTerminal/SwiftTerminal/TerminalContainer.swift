import SwiftUI
import Terminal

struct TerminalContainerRepresentable: NSViewRepresentable {
  let model: WindowModel
  let coordinator: AppCoordinator

  func makeNSView(context: Context) -> TerminalContainerView {
    let container = TerminalContainerView()
    container.onSessionClose = { [model] id in
      model.closeSession(id)
    }
    container.onTitleUpdate = { [model] title, sessionID in
      model.updateTitle(title, for: sessionID)
    }
    coordinator.registerContainer(container, for: model.id)
    return container
  }

  func updateNSView(_ container: TerminalContainerView, context: Context) {
    container.update(
      sessions: model.sessions,
      selectedID: model.selectedSessionID,
      consumePending: { coordinator.consumePendingTransfer(for: $0) }
    )
  }

  static func dismantleNSView(_ nsView: TerminalContainerView, coordinator: ()) {
    nsView.teardownAll()
  }
}

class TerminalContainerView: NSView {
  private var terminalViews: [UUID: TerminalView] = [:]
  private var detachedIDs: Set<UUID> = []
  private var currentSelectedID: UUID?
  var onSessionClose: ((UUID) -> Void)?
  var onTitleUpdate: ((String, UUID) -> Void)?

  func update(
    sessions: [TerminalSession],
    selectedID: UUID?,
    consumePending: ((UUID) -> TerminalView?)? = nil
  ) {
    let sessionIDs = Set(sessions.map(\.id))

    for id in terminalViews.keys where !sessionIDs.contains(id) {
      if detachedIDs.contains(id) {
        terminalViews.removeValue(forKey: id)
        detachedIDs.remove(id)
        continue
      }
      terminalViews[id]?.teardown()
      terminalViews[id]?.removeFromSuperview()
      terminalViews.removeValue(forKey: id)
    }

    for session in sessions where terminalViews[session.id] == nil {
      if let existingView = consumePending?(session.id) {
        adoptView(existingView, for: session.id)
      } else {
        let view = TerminalView(frame: bounds)
        view.autoresizingMask = [.width, .height]
        let sessionID = session.id
        view.onClose = { [weak self] in
          self?.onSessionClose?(sessionID)
        }
        view.onTitleChange = { [weak self] title in
          self?.onTitleUpdate?(title, sessionID)
        }
        addSubview(view)
        terminalViews[session.id] = view
      }
    }

    for (id, view) in terminalViews {
      let hidden = id != selectedID
      view.isHidden = hidden
      view.setOccluded(hidden)
    }

    if selectedID != currentSelectedID {
      currentSelectedID = selectedID
      if let selectedID, let selectedView = terminalViews[selectedID] {
        DispatchQueue.main.async {
          self.window?.makeFirstResponder(selectedView)
        }
      }
    }
  }

  func teardownAll() {
    for (_, view) in terminalViews {
      view.teardown()
      view.removeFromSuperview()
    }
    terminalViews.removeAll()
  }

  func detachView(for sessionID: UUID) -> TerminalView? {
    guard let view = terminalViews.removeValue(forKey: sessionID) else { return nil }
    detachedIDs.insert(sessionID)
    view.setOccluded(true)
    view.removeFromSuperview()
    return view
  }

  private func adoptView(_ view: TerminalView, for sessionID: UUID) {
    view.frame = bounds
    view.autoresizingMask = [.width, .height]
    let sid = sessionID
    view.onClose = { [weak self] in
      self?.onSessionClose?(sid)
    }
    view.onTitleChange = { [weak self] title in
      self?.onTitleUpdate?(title, sid)
    }
    addSubview(view)
    terminalViews[sessionID] = view
  }
}
