import SwiftUI
import Terminal

struct TerminalContainerRepresentable: NSViewRepresentable {
  let manager: TerminalManager

  func makeNSView(context: Context) -> TerminalContainerView {
    let container = TerminalContainerView()
    container.onSessionClose = { [manager] id in
      manager.closeSession(id)
    }
    return container
  }

  func updateNSView(_ container: TerminalContainerView, context: Context) {
    container.update(sessions: manager.sessions, selectedID: manager.selectedSessionID)
  }
}

class TerminalContainerView: NSView {
  private var terminalViews: [UUID: TerminalView] = [:]
  private var currentSelectedID: UUID?
  var onSessionClose: ((UUID) -> Void)?

  func update(sessions: [TerminalSession], selectedID: UUID?) {
    let sessionIDs = Set(sessions.map(\.id))

    for id in terminalViews.keys where !sessionIDs.contains(id) {
      terminalViews[id]?.teardown()
      terminalViews[id]?.removeFromSuperview()
      terminalViews.removeValue(forKey: id)
    }

    for session in sessions where terminalViews[session.id] == nil {
      let view = TerminalView(frame: bounds)
      view.autoresizingMask = [.width, .height]
      let sessionID = session.id
      view.onClose = { [weak self] in
        self?.onSessionClose?(sessionID)
      }
      addSubview(view)
      terminalViews[session.id] = view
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
}
