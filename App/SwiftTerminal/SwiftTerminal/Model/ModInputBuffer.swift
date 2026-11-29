import Mods

@MainActor
final class ModInputBuffer {
  enum Input: Equatable {
    case state(ModState)
    case event(ModEvent)
    case click(UInt64)

    var isState: Bool {
      if case .state = self { return true }
      return false
    }
  }

  let changes: AsyncStream<Void>
  private let wake: AsyncStream<Void>.Continuation
  private var pending: [Input] = []
  private var finished = false

  init() {
    (changes, wake) = AsyncStream.makeStream(bufferingPolicy: .bufferingNewest(1))
  }

  func send(_ input: Input) {
    guard !finished else { return }
    if input.isState {
      pending.removeAll(where: \.isState)
    } else if pending.lazy.count(where: { !$0.isState }) == ModLimits.pendingActions,
              let oldest = pending.firstIndex(where: { !$0.isState }) {
      pending.remove(at: oldest)
    }
    pending.append(input)
    wake.yield(())
  }

  func next() -> Input? {
    pending.isEmpty ? nil : pending.removeFirst()
  }

  func finish() {
    finished = true
    pending.removeAll()
    wake.finish()
  }
}
