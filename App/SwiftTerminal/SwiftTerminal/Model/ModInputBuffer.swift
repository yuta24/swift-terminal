import Foundation
import Mods

@MainActor
final class ModInputBuffer {
  enum Input: Equatable {
    case state(ModState)
    case event(ModEvent)
    case click(UInt64)
    case input(ModNode.InputAction, path: [UInt32], text: String, revision: UInt64, overlayID: UUID?)
    case dismissOverlay(UUID)

    var isAction: Bool {
      switch self {
      case .event, .click, .input: true
      case .state, .dismissOverlay: false
      }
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
    switch input {
    case .state:
      pending.removeAll { if case .state = $0 { true } else { false } }
    case .dismissOverlay:
      // A newer visible overlay supersedes the previous one in this runtime.
      pending.removeAll { if case .dismissOverlay = $0 { true } else { false } }
    case .event, .click, .input:
      if pending.lazy.count(where: \.isAction) == ModLimits.pendingActions,
         let oldest = pending.firstIndex(where: \.isAction) {
        pending.remove(at: oldest)
      }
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
