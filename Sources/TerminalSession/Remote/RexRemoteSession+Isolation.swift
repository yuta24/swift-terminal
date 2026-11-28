import Foundation

/// How code outside the actor enters it. The actor's executor is `queue`, so both paths run on
/// that serial queue in order.
extension RexRemoteSession {
  /// Runs `body` on the actor, after everything already queued (FIFO on `queue`). For the
  /// synchronous protocol methods and for callbacks from outside the actor.
  nonisolated func enqueue(_ body: @escaping @Sendable (isolated RexRemoteSession) -> Void) {
    queue.async { self.assumeIsolated(body) }
  }

  /// `enqueue` after `delay`.
  nonisolated func enqueue(after delay: DispatchTimeInterval,
                           _ body: @escaping @Sendable (isolated RexRemoteSession) -> Void) {
    queue.asyncAfter(deadline: .now() + delay) { self.assumeIsolated(body) }
  }

  /// Reads actor state from a synchronous caller: directly when the caller already runs on
  /// `queue` (a `queue.sync` there would deadlock), otherwise through `queue.sync`.
  nonisolated func readSynchronously<Value: Sendable>(
    _ body: (isolated RexRemoteSession) -> Value
  ) -> Value {
    if DispatchQueue.getSpecific(key: queueKey) == true { return assumeIsolated(body) }
    return queue.sync { assumeIsolated(body) }
  }
}
