import Foundation

extension RexRemoteSession {
  /// Link events, on the session queue.
  func handleLink(_ event: RexSessionLink.Event) {
    guard !closed else { return }
    switch event {
    case let .blockClosed(id) where id == blockID:
      receive?(.error("Rex block closed"))
    case .sessionDestroyed:
      setStatus(nil)
      receive?(.error("Rex session was destroyed"))
    case .connectionLost:
      setStatus(Self.reconnectingStatus)
      connectionGeneration += 1
      if writes.inFlight != nil {
        // Its answer is gone with the connection; it may have been typed already.
        writes.abandonInFlight()
        messageCounts["abandoned_write", default: 0] += 1
      }
      sentSize = nil
    case let .reconnected(resumed):
      if resumed {
        if restartTask == nil { setStatus(nil) }
      } else {
        // A new client: the old client's streams end when the server lets it go, so open a new
        // one now (new ticket, fresh snapshot).
        restartStream()
      }
      Task { [weak self] in
        guard let self else { return }
        // A resumed owner gets its blocks back unless someone else took them meanwhile.
        if !resumed { await claimOwnership() }
        queue.async {
          self.pumpWrites()
          self.scheduleResize()
        }
      }
    default:
      break
    }
  }
}
