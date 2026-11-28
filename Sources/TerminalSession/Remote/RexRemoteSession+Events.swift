import Foundation

extension RexRemoteSession {
  /// Link events, on the actor.
  func handleLink(_ event: RexSessionLink.Event) {
    guard !closed else { return }
    switch event {
    case let .blockClosed(id) where id == blockID:
      receive?(.error("Rex block closed"))
    case .sessionDestroyed:
      setStatus(nil)
      receive?(.error("Rex session was destroyed"))
    case let .connectionLost(generation):
      setStatus(Self.reconnectingStatus)
      // Its answer is gone with the connection; it may have been typed already. Only here, and
      // only for a write on that connection: a data stream that reconnects keeps the control
      // connection, and a write sent on a newer one stays in flight.
      abandonWriteInFlight(lostControl: generation)
      sentSize = nil
    case let .reconnected(resumed):
      if resumed {
        if restartTask == nil { setStatus(nil) }
      } else {
        // A new client: the old client's streams end when the server lets it go, so open a new
        // one now (new ticket, fresh snapshot).
        restartStream()
      }
      // Input and the size go now, without waiting for the claim: a resize from a client that
      // is not the owner applies once it becomes the owner (`com.superlogical.terminal.resize`).
      pumpWrites()
      scheduleResize()
      // A resumed owner gets its blocks back unless someone else took them meanwhile. A claim
      // whose answer was lost with the old connection is asked again. Decided and reserved here,
      // on the actor: a task that starts late sends nothing once an answer was taken, and a
      // claim already running only sends once more.
      if !resumed || claimPending, reserveClaim() {
        let run: @Sendable () async -> Void = { [weak self] in await self?.runClaims() }
        if let start = claimTaskForTesting {
          start(run)
        } else {
          Task { await run() }
        }
      }
    default:
      break
    }
  }
}
