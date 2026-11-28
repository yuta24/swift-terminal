@testable import TerminalSession
import Testing

@Suite("Rex link registry")
struct RexLinkRegistryTests {
  @Test func sharesTheLiveLinkAndCountsEachUser() {
    let registry = RexLinkRegistry()
    let first = registry.link(socketPath: "/nonexistent", sessionID: "session:a")
    let second = registry.link(socketPath: "/nonexistent", sessionID: "session:a")
    #expect(first === second)
    #expect(first.state.withLock { $0.references } == 2)
    first.release()
    #expect(first.isUsable)
    first.release()
    #expect(!first.isUsable)
    #expect(registry.link(socketPath: "/nonexistent", sessionID: "session:a") !== first)
  }

  /// The race this guards against: the last `release()` dropped the count to zero on one thread,
  /// and before its `close()` ran, `link()` on another thread handed the same link out again.
  /// `releaseReference()` is the part of `release()` before `close()`, so this is that ordering,
  /// fixed by hand instead of by thread timing.
  @Test func neverHandsOutALinkWhoseLastReleaseIsClosingIt() {
    let registry = RexLinkRegistry()
    let old = registry.link(socketPath: "/nonexistent", sessionID: "session:b")
    #expect(old.releaseReference())

    let fresh = registry.link(socketPath: "/nonexistent", sessionID: "session:b")
    #expect(fresh !== old)
    #expect(old.state.withLock { $0.references } == 0)
    #expect(fresh.state.withLock { $0.references } == 1)

    // The old link's close finishes afterwards; it must not drop the new link from the registry.
    old.close()
    #expect(registry.link(socketPath: "/nonexistent", sessionID: "session:b") === fresh)
    #expect(fresh.state.withLock { $0.references } == 2)
  }

  @Test func aClosingLinkIsNotRetained() {
    let link = RexSessionLink(socketPath: "/nonexistent", sessionID: "session:c")
    link.retain()
    #expect(link.retainIfUsable())
    link.release()
    #expect(link.releaseReference())
    #expect(!link.retainIfUsable())
    #expect(link.state.withLock { $0.references } == 0)
  }
}
