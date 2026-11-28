import Foundation

extension RexSessionLink {
  func startEvents(_ control: RexControlClient) {
    let events = control.events
    let task = Task { [weak self] in
      for await event in events {
        self?.handle(event)
      }
      // The stream ends when the connection does.
      await self?.controlLost(control)
    }
    state.withLock { $0.eventTask = task }
  }

  func handle(_ event: RexControlEvent) {
    let sessionID = sessionID
    switch event {
    case let .session(id, type, payload) where id == sessionID:
      switch type {
      case "session_view_changed":
        requestViewRefresh(revision: payload["revision"]?.int)
      case "block_closed":
        if let block = payload["block_id"]?.string { emit(.blockClosed(block)) }
      case "session_destroyed":
        emit(.sessionDestroyed)
      default:
        break
      }
    case let .server(type, payload) where type == "session_destroyed":
      if payload["session_id"]?.string == sessionID { emit(.sessionDestroyed) }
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

  func requestViewRefresh(revision: Int?) {
    let start = state.withLock { $0.refresh.request(revision: revision, held: $0.view?.revision ?? -1) }
    if start { fetchView() }
  }

  private func fetchView() {
    guard let (control, sessionID) = state.withLock({ state in
      state.control.flatMap { control in state.sessionID.map { (control, $0) } }
    }) else { return }
    let payload = JSONValue.object(["session_id": .string(sessionID)])
    Task { [weak self] in
      let json = try? await control.call("session.view", payload)
      guard let self else { return }
      let fresh = json.map(RexSessionView.init(json:))
      let (accepted, again) = state.withLock { state -> (RexSessionView?, Bool) in
        var accepted: RexSessionView?
        if let fresh, fresh.revision >= (state.view?.revision ?? -1) {
          state.view = fresh
          state.counts["view_refresh", default: 0] += 1
          accepted = fresh
        }
        return (accepted, state.refresh.finished(fetched: fresh?.revision))
      }
      if let accepted { emit(.view(accepted)) }
      if again { fetchView() }
    }
  }

  // MARK: - Reconnect

  /// The server keeps a dropped client for 60 seconds; attempts back off 0.5, 1, 2, 4, 8, 8, 8 s.
  func controlLost(_ lost: RexControlClient) async {
    let current = state.withLock { state -> Bool in
      guard !state.closed, state.control === lost else { return false }
      state.down = true
      return true
    }
    guard current, !Task.isCancelled else { return }
    count("control_lost")
    emit(.connectionLost)
    for attempt in 1 ... Self.maxReconnectAttempts {
      try? await Task.sleep(for: Self.backoff(attempt))
      guard !Task.isCancelled, state.withLock({ !$0.closed }) else { return }
      if await reconnectControl() { return }
    }
    state.withLock { $0.failed = true }
    emit(.reconnectFailed)
  }

  private func reconnectControl() async -> Bool {
    var info = RexControlClient.ClientInfo()
    info.name = clientName
    // The newest token. An attempt that got no welcome changed nothing, so it is still the newest.
    let (token, sessionID) = state.withLock { ($0.reconnectToken, $0.sessionID) }
    guard let sessionID,
          let next = try? await RexControlClient.connect(socketPath: socketPath, client: info, reconnectToken: token)
    else { return false }
    let welcome = await next.welcome
    state.withLock { $0.reconnectToken = welcome?.reconnectToken }
    let resumed = welcome?.resumed == true
    if !resumed {
      // A new client: attach again (the old client's data streams end with it).
      do {
        _ = try await next.call("session.attach", .object(["session_id": .string(sessionID)]))
      } catch {
        await next.close()
        return false
      }
    }
    let installed = state.withLock { state -> Bool in
      guard !state.closed else { return false }
      state.control = next
      state.down = false
      state.clientID = welcome?.clientID ?? state.clientID
      state.counts[resumed ? "control_resumed" : "control_new_client", default: 0] += 1
      return true
    }
    guard installed else {
      await next.close()
      return true
    }
    startEvents(next)
    emit(.reconnected(resumed: resumed))
    requestViewRefresh(revision: nil)
    return true
  }
}
