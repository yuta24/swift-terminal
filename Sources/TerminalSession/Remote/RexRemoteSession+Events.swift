import Foundation

/// Decides when to call `session.view` again. Pure, so it can be tested without a server.
struct RexViewRefreshState: Equatable {
  /// A `session.view` call is running.
  var inFlight = false
  /// Refresh again once the running call returns.
  var again = false
  /// The highest revision any event announced.
  var announced = -1

  /// Returns whether to start a call now.
  mutating func request(revision: Int?, held: Int) -> Bool {
    if let revision {
      announced = max(announced, revision)
      guard revision > held else { return false }
    }
    if inFlight {
      again = true
      return false
    }
    inFlight = true
    return true
  }

  /// Returns whether to start another call after one returned with `fetched` (nil: failed).
  mutating func finished(fetched: Int?) -> Bool {
    inFlight = false
    let stale = fetched.map { $0 < announced } ?? false
    defer { again = false }
    guard again || stale else { return false }
    inFlight = true
    return true
  }
}

extension RexRemoteSession {
  /// The newest `session.view` seen, if attached.
  public func currentView() -> RexSessionView? {
    queue.sync { view }
  }

  func startEvents(_ control: RexControlClient) {
    let events = control.events
    eventTask = Task { [weak self] in
      for await event in events {
        self?.handle(event)
      }
      // The stream ends when the connection does.
      await self?.controlLost(control)
    }
  }

  func handle(_ event: RexControlEvent) {
    switch event {
    case let .session(id, type, payload) where id == sessionID:
      handleSessionEvent(type, payload)
    case let .server(type, payload) where type == "session_destroyed":
      if payload["session_id"]?.string == sessionID { ended("Rex session was destroyed") }
    case let .dropped(_, id, _) where id == nil || id == sessionID:
      // The dropped event might have changed the view; re-read it.
      count("event_dropped")
      requestViewRefresh(revision: nil)
    case .gap:
      count("event_gap")
      requestViewRefresh(revision: nil)
    case .promptRequested:
      count("prompt_declined")
    default:
      break
    }
  }

  private func handleSessionEvent(_ type: String, _ payload: JSONValue) {
    switch type {
    case "session_view_changed":
      requestViewRefresh(revision: payload["revision"]?.int)
    case "block_closed" where payload["block_id"]?.string == blockID:
      ended("Rex block closed")
    case "session_destroyed":
      ended("Rex session was destroyed")
    default:
      break
    }
  }

  private func count(_ key: String) {
    queue.async { self.messageCounts[key, default: 0] += 1 }
  }

  private func ended(_ message: String) {
    queue.async {
      guard !self.closed else { return }
      self.receive?(.error(message))
    }
  }

  func requestViewRefresh(revision: Int?) {
    let start = queue.sync { viewRefresh.request(revision: revision, held: view?.revision ?? -1) }
    if start { fetchView() }
  }

  private func fetchView() {
    guard let control else { return }
    let payload = JSONValue.object(["session_id": .string(sessionID)])
    Task { [weak self] in
      let json = try? await control.call("session.view", payload)
      guard let self else { return }
      let fresh = json.map(RexSessionView.init(json:))
      let again = queue.sync {
        if let fresh, fresh.revision >= (view?.revision ?? -1) {
          view = fresh
          messageCounts["view_refresh", default: 0] += 1
        }
        return viewRefresh.finished(fetched: fresh?.revision)
      }
      if again { fetchView() }
    }
  }
}
