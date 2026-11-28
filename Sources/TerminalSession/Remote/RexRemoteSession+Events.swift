import Foundation

extension RexRemoteSession {
  /// Link events, on the session queue.
  func handleLink(_ event: RexSessionLink.Event) {
    guard !closed else { return }
    switch event {
    case let .blockClosed(id) where id == blockID:
      receive?(.error("Rex block closed"))
    case .sessionDestroyed:
      receive?(.error("Rex session was destroyed"))
    case .connectionLost:
      connectionGeneration += 1
      if writes.inFlight != nil {
        // Its answer is gone with the connection; it may have been typed already.
        writes.abandonInFlight()
        messageCounts["abandoned_write", default: 0] += 1
      }
      sentSize = nil
    case let .reconnected(resumed):
      Task { [weak self] in
        guard let self else { return }
        // A resumed owner gets its blocks back unless someone else took them meanwhile.
        if !resumed { await claimOwnership() }
        queue.async {
          self.pumpWrites()
          self.scheduleResize()
        }
      }
    case .reconnectFailed:
      receive?(.error("Rex control connection lost"))
    default:
      break
    }
  }
}
