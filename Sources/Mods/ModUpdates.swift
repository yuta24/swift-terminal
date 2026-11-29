import Synchronization

/// Retains the latest presentation and a bounded number of effects in arrival order.
public final class ModUpdates: Sendable {
  private struct State {
    var pending: [ModRuntime.Update] = []
    var effects = 0
  }

  public let changes: AsyncStream<Void>
  private let wake: AsyncStream<Void>.Continuation
  private let state = Mutex(State())

  init() {
    (changes, wake) = AsyncStream.makeStream(bufferingPolicy: .bufferingNewest(1))
  }

  func send(_ update: ModRuntime.Update) {
    state.withLock { state in
      switch update {
      case .presentation:
        state.pending.removeAll { if case .presentation = $0 { true } else { false } }
      case .effect:
        if state.effects == ModLimits.pendingEffects {
          if let oldest = state.pending.firstIndex(where: Self.isEffect) {
            state.pending.remove(at: oldest)
          }
        } else {
          state.effects += 1
        }
      }
      state.pending.append(update)
    }
    wake.yield(())
  }

  public func next() -> ModRuntime.Update? {
    state.withLock { state in
      guard !state.pending.isEmpty else { return nil }
      let next = state.pending.removeFirst()
      if Self.isEffect(next) { state.effects -= 1 }
      return next
    }
  }

  func finish() {
    wake.finish()
  }

  private static func isEffect(_ update: ModRuntime.Update) -> Bool {
    if case .effect = update { return true }
    return false
  }
}
