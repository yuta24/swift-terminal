import Foundation

/// Whether a result that arrives after an `await` still belongs to this pane: open, and on its
/// current control connection. Data stream results are checked by attempt instead
/// (`RexRemoteSession+Stream.swift`).
extension RexRemoteSession {
  /// What `connect` and `openStream` throw when the pane closed (or the task was cancelled)
  /// while they waited.
  static let closedWhileOpening = "Rex pane closed"

  /// After an `await` in `connect` / `openStream`: throws when the pane was closed or the task
  /// cancelled meanwhile, so that nothing is installed or registered for a closed pane.
  func ensureStillOpen() throws {
    if closed || Task.isCancelled { throw RexError.connectionClosed(Self.closedWhileOpening) }
  }

  /// After a control RPC: whether its answer is for this open pane and came on the control
  /// connection that is current now (`generation` from `link.currentControl` at the request).
  /// Not while the control connection is down: that answer is from the lost one.
  func isCurrent(controlGeneration generation: Int) -> Bool {
    !closed && link.currentControl?.generation == generation
  }

  /// After a control RPC that failed: whether the failure is the current connection's answer.
  /// Only the server's own answer (`RexError.remote`) is: any other failure (closed, not sent, a
  /// close status, a Network.framework error) means the connection went away without answering,
  /// and the request is made again after the reconnect.
  func isCurrent(failure: Error, controlGeneration generation: Int) -> Bool {
    guard case RexError.remote = failure else { return false }
    return isCurrent(controlGeneration: generation)
  }

  /// A control RPC that failed because the connection broke the protocol: not the current
  /// connection's answer (the request is made again after the reconnect), but shown while the pane
  /// is open, so that a peer that keeps breaking it does not fail silently.
  func isShownViolation(_ failure: Error) -> Bool {
    guard !closed, case RexError.protocolViolation = failure else { return false }
    return true
  }

  /// The write in flight when the control connection it went on (`generation`) is lost: its
  /// answer is gone with the connection, so it is given up instead of blocking the queue. It may
  /// have been typed already, so it is not sent again. A write on another connection stays.
  func abandonWriteInFlight(lostControl generation: Int) {
    guard writes.inFlight != nil, writes.inFlightControl == generation else { return }
    writes.abandonInFlight()
    messageCounts["abandoned_write", default: 0] += 1
  }
}
