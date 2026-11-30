import Foundation
import Synchronization

/// The VT callback only mutates records. The owner arms delivery after processing input.
final class ProgramStatusUpdates: Sendable {
  private struct State {
    var records = ProgramStatusRecords()
    var dirty = false
    var scheduled = false
  }

  private let state = Mutex(State())

  @discardableResult
  func update(_ change: (inout ProgramStatusRecords) -> Bool) -> Bool {
    state.withLock { state in
      guard change(&state.records) else { return false }
      state.dirty = true
      return true
    }
  }

  func schedule(
    _ enqueue: (DispatchTimeInterval, @escaping @Sendable () -> Void) -> Void,
    receive: @escaping @Sendable (SessionEvent) -> Void
  ) {
    let shouldSchedule = state.withLock { state in
      guard state.dirty, !state.scheduled else { return false }
      state.scheduled = true
      return true
    }
    guard shouldSchedule else { return }
    enqueue(.milliseconds(100)) { [weak self] in
      if let records = self?.takePending(timerFired: true) { receive(.programStatus(records)) }
    }
  }

  /// Deliver the final snapshot before exit, which can tear down the session.
  func programExited(receive: (SessionEvent) -> Void) {
    update { $0.removeOngoing() }
    if let records = takePending(timerFired: false) { receive(.programStatus(records)) }
  }

  private func takePending(timerFired: Bool) -> ProgramStatusRecords? {
    state.withLock { state in
      if timerFired { state.scheduled = false }
      guard state.dirty else { return nil }
      state.dirty = false
      return state.records
    }
  }
}
