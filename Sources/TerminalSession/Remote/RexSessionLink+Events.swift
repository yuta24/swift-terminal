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

  enum ReconnectOutcome {
    case connected
    case retry
    /// The server no longer has the session (for example after it restarted).
    case sessionGone
  }

  /// The server keeps a dropped client for 60 seconds. Attempts back off 0.5, 1, 2, 4, 8 s and
  /// then go on every 8 s for as long as the link is open, so a server that was away longer (a
  /// restart, a sleeping Mac) is picked up again as a new client. The token is sent every time;
  /// once it has expired the server starts a new client (`resumed` false) and the link attaches
  /// again.
  func controlLost(_ lost: RexControlClient) async {
    let generation = state.withLock { state -> Int? in
      guard !state.closed, state.control === lost else { return nil }
      state.down = true
      return state.controlGeneration
    }
    guard let generation, !Task.isCancelled else { return }
    count("control_lost")
    emit(.connectionLost(generation: generation))
    var attempt = 0
    while true {
      attempt += 1
      try? await Task.sleep(for: Self.backoff(attempt))
      guard !Task.isCancelled, state.withLock({ !$0.closed }) else { return }
      switch await reconnectControl() {
      case .connected:
        return
      case .retry:
        if attempt == Self.maxReconnectAttempts { count("control_reconnect_slow") }
      case .sessionGone:
        state.withLock { $0.failed = true }
        emit(.sessionDestroyed)
        return
      }
    }
  }

  /// Forgets the control reconnect token, so the next connection starts a new client (tests).
  public func forgetReconnectToken() {
    state.withLock { $0.reconnectToken = nil }
  }

  private func reconnectControl() async -> ReconnectOutcome {
    var info = RexControlClient.ClientInfo()
    info.name = clientName
    // The newest token. An attempt that got no welcome changed nothing, so it is still the newest.
    // A server that is busy may close the attempt (1013 try again later); the next one backs off.
    let (token, sessionID) = state.withLock { ($0.reconnectToken, $0.sessionID) }
    guard let sessionID,
          let next = try? await RexControlClient.connect(socketPath: socketPath, client: info, reconnectToken: token)
    else { return .retry }
    let welcome = await next.welcome
    state.withLock { $0.reconnectToken = welcome?.reconnectToken }
    let resumed = welcome?.resumed == true
    if !resumed {
      // A new client (the token expired or was refused): attach again. The old client's data
      // streams end when the server lets it go; panes open new ones on `.reconnected(false)`.
      do {
        _ = try await next.call("session.attach", .object(["session_id": .string(sessionID)]))
      } catch {
        await next.close()
        if case let RexError.remote(code, _, _) = error, code == "session_not_found" { return .sessionGone }
        return .retry
      }
    }
    let installed = state.withLock { state -> Bool in
      guard !state.closed else { return false }
      state.control = next
      state.controlGeneration += 1
      state.down = false
      state.clientID = welcome?.clientID ?? state.clientID
      state.counts[resumed ? "control_resumed" : "control_new_client", default: 0] += 1
      return true
    }
    guard installed else {
      await next.close()
      return .connected
    }
    startEvents(next)
    emit(.reconnected(resumed: resumed))
    requestViewRefresh(revision: nil)
    return .connected
  }
}
