import Foundation
import Synchronization
@testable import TerminalSession
import Testing

/// Results that arrive after an `await` must belong to the open pane (review finding 5). No
/// server: a gated link holds `connect` while the pane closes. The server orderings are in
/// `RexStreamOwnershipTests`.
@Suite("Rex stale results")
struct RexStaleResultTests {
  private static let missingSocket = "/nonexistent/swift-terminal-tests/rex.sock"
  private static let view = """
  {"revision":1,"session_id":"session:a","label":"work","active_window_id":"window:1",
   "windows":[{"window_id":"window:1","label":"one","focused_block_id":"block:x","layers":[
     {"layer_id":"layer:1","kind":"tiled","bounds":[0,0,1,1],"layout":null,"blocks":[
       {"block_id":"block:x","creator_name":"com.superlogical.terminal","label":"x"}]}]}]}
  """

  // MARK: 5

  /// Closed while `connect` waits for the shared link: it throws, opens no data stream, and
  /// installs and subscribes nothing.
  @Test func connectThatOutlivesCloseThrowsAndRegistersNothing() async throws {
    let (link, gate) = try Self.gatedLink()
    let session = RexRemoteSession(socketPath: Self.missingSocket, target: RexTarget(sessionID: "session:a"),
                                   link: link)
    let connecting = Task { try await session.connect() }
    try await bounded { await session.waitUntilConnecting() }
    session.close()
    try await bounded { await session.drain() }
    gate.finish()
    let result = try #require(await finished(connecting))
    guard case let .failure(RexError.connectionClosed(what)) = result else {
      Issue.record("expected connectionClosed, got \(result)")
      return
    }
    #expect(what == RexRemoteSession.closedWhileOpening)
    #expect(link.state.withLock { $0.handlers.isEmpty })
    #expect(session.currentFrame() == nil)
  }

  /// The same through `start`: closing a pane that is still connecting shows no failure.
  @Test func startClosedWhileConnectingShowsNothing() async throws {
    let (link, gate) = try Self.gatedLink()
    let session = RexRemoteSession(socketPath: Self.missingSocket, target: RexTarget(sessionID: "session:a"),
                                   link: link)
    let events = Events()
    try session.start { event in events.append(event) }
    let task = try await bounded { await session.waitForConnectTask() }
    session.close()
    try await bounded { await session.drain() }
    gate.finish()
    try await bounded { await task?.value }
    try await bounded { await session.drain() }
    #expect(events.isEmpty)
    #expect(link.state.withLock { $0.handlers.isEmpty })
  }

  // MARK: - Helpers

  /// A link whose `connect()` waits for `gate` to finish and then returns the fixture view.
  private static func gatedLink() throws -> (RexSessionLink, AsyncStream<Void>.Continuation) {
    let view = try RexSessionView(json: JSONValue.parse(Data(Self.view.utf8)))
    let link = RexSessionLink(socketPath: missingSocket, sessionID: "session:a")
    // One count for the pane (as the registry gives it) and one for a holder, so the link stays
    // open after the pane closes.
    link.retain()
    link.retain()
    let (stream, gate) = AsyncStream<Void>.makeStream()
    link.state.withLock { state in
      state.sessionID = "session:a"
      state.view = view
      state.connectTask = Task {
        for await _ in stream {}
        return view
      }
    }
    return (link, gate)
  }
}

private final class Events: Sendable {
  private let stored = Mutex(0)

  var isEmpty: Bool {
    stored.withLock { $0 == 0 }
  }

  func append(_: SessionEvent) {
    stored.withLock { $0 += 1 }
  }
}

extension RexRemoteSession {
  /// Runs after everything already queued on the actor.
  fileprivate func drain() {}

  /// `connect` sets `receive` before its first `await` (the shared link), so once `receive` is
  /// set it waits there.
  fileprivate func waitUntilConnecting() async {
    while receive == nil {
      await Task.yield()
    }
  }

  fileprivate func waitForConnectTask() async -> Task<Void, Never>? {
    while connectTask == nil {
      await Task.yield()
    }
    return connectTask
  }
}
