import Foundation
import Synchronization
@testable import TerminalSession
import Testing

/// `RexRemoteSession` as an actor on its queue, without a server.
@Suite("Rex remote session actor")
struct RexRemoteSessionActorTests {
  private static let missingSocket = "/nonexistent/swift-terminal-tests/rex.sock"

  private static func session() -> RexRemoteSession {
    RexRemoteSession(socketPath: missingSocket, target: RexTarget(sessionID: "session:test"))
  }

  /// The predicate is the caller's code: calling the synchronous readers from it must not
  /// `queue.sync` into the queue it runs on.
  @Test func predicateMayCallTheSynchronousReaders() async throws {
    let session = Self.session()
    defer { session.close() }
    try await bounded { try await session.installTestScreen() }
    let frame = await session.waitForFrame(timeout: 1) { frame in
      !session.diagnostics().keys.contains("never") && session.currentFrame()?.columns == frame.columns
    }
    #expect(frame?.columns == 20)
  }

  /// Code already on the session's queue (for example a `receive` handler) may read too.
  @Test func synchronousReadersWorkOnTheSessionQueue() async throws {
    let session = Self.session()
    defer { session.close() }
    try await bounded { try await session.installTestScreen() }
    let (columns, counts) = try await bounded { await session.readFromInside() }
    #expect(columns == 20)
    #expect(counts["exit_code"] == nil)
  }

  /// A failed connect reports its failure after `close()`'s state changes, as before the actor.
  @Test func failureIsReportedAfterTheSessionClosed() async throws {
    let session = Self.session()
    let seen = Seen()
    try session.start { event in
      switch event {
      case .frame:
        seen.record("frame", closed: session.assumeIsolated { $0.closed })
      case .error:
        seen.record("error", closed: session.assumeIsolated { $0.closed })
      default:
        break
      }
    }
    let deadline = Date().addingTimeInterval(10)
    while seen.events.count < 2, Date() < deadline {
      try await Task.sleep(for: .milliseconds(20))
    }
    let events = seen.events
    let names = events.map(\.name)
    let allClosed = events.allSatisfy(\.closed)
    #expect(names == ["frame", "error"])
    #expect(allClosed)
  }
}

private final class Seen: Sendable {
  struct Event {
    var name: String
    var closed: Bool
  }

  private let stored = Mutex([Event]())

  var events: [Event] {
    stored.withLock { $0 }
  }

  func record(_ name: String, closed: Bool) {
    stored.withLock { $0.append(Event(name: name, closed: closed)) }
  }
}

extension RexRemoteSession {
  fileprivate func installTestScreen() throws {
    let screen = try VTScreen(columns: 20, rows: 4)
    screen.feed(Data("ready".utf8))
    self.screen = screen
  }

  fileprivate func readFromInside() -> (Int?, [String: Int]) {
    (currentFrame()?.columns, diagnostics())
  }
}
