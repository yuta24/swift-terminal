import Foundation
import Synchronization
@testable import TerminalSession
import Testing

/// Orderings against `RexMockServer` (second review, A to C): each data stream attempt is owned
/// and closed as one thing, writes follow their control connection, and a pane connects and
/// closes once. The server holds a request or a stream step until the test lets it go.
@Suite("Rex stream ownership")
struct RexStreamOwnershipTests {
  // MARK: A

  /// A data stream that starts over while a write waits for its answer: the write stays in
  /// flight on its control connection, and the next one goes only after that answer.
  @Test func writesStayInOrderAcrossADataRestart() async throws {
    let server = try RexMockServer()
    defer { server.stop() }
    server.setPolicy { $0.writeData == "A" ? .hold : .answer }
    let restart = MockGate()
    server.setData { connection in
      guard connection.index == 1 else { return connection.serve() }
      connection.upgrade()
      _ = connection.readHandshake()
      connection.welcome()
      connection.sendSnapshot()
      restart.wait()
      connection.close(code: 1013)
    }
    let (session, link) = sharedLinkPane(server)
    defer {
      session.close()
      link.close()
    }
    _ = try await bounded { try await session.connect() }
    session.send(Data("A".utf8))
    #expect(await eventually { server.logged("request \(terminalWrite) A") })
    restart.open()
    #expect(await eventually { await session.liveAttempt() == 2 })
    session.send(Data("B".utf8))
    // Decided on the actor when B was queued: B waits behind A.
    #expect(try await bounded { await session.inputState() } == "1:B")
    try #require(server.requests(terminalWrite).first).answer(.ok(.object([:])))
    #expect(await eventually { server.logged("reply \(terminalWrite) B") })
    session.send(Data("C".utf8))
    #expect(await eventually { server.logged("reply \(terminalWrite) C") })
    let writes = server.log.filter { $0.contains(terminalWrite) }
    #expect(writes == ["A", "B", "C"].flatMap { ["request \(terminalWrite) \($0)", "reply \(terminalWrite) \($0)"] })
    let counts = session.diagnostics()
    #expect(counts["abandoned_write"] == nil)
    #expect(counts["data_restart"] == 1)
  }

  // MARK: B

  /// A second `connect` fails and changes nothing: one data stream, one subscription.
  @Test func aPaneConnectsOnce() async throws {
    let server = try RexMockServer()
    defer { server.stop() }
    let (session, link) = sharedLinkPane(server)
    defer {
      session.close()
      link.close()
    }
    _ = try await bounded { try await session.connect() }
    do {
      _ = try await bounded { try await session.connect() }
      Issue.record("the second connect succeeded")
    } catch let RexError.protocolViolation(what) {
      #expect(what == RexRemoteSession.connectedTwice)
    }
    #expect(server.dataConnections == 1)
    #expect(link.state.withLock { $0.handlers.count } == 1)
    #expect(await !session.closed)
    #expect(session.currentFrame() != nil)
  }

  /// A RESUME of an attempt that a restart closed: its connection is closed while it opens and
  /// never carries a RESUME; the restart's stream stays the live one.
  @Test func aClosedAttemptsResumeNeverTakesTheStream() async throws {
    let server = try RexMockServer()
    defer { server.stop() }
    let drop = MockGate()
    let release = MockGate()
    server.setData { connection in
      switch connection.index {
      case 1:
        connection.upgrade()
        _ = connection.readHandshake()
        connection.welcome()
        connection.sendSnapshot()
        drop.wait()
        connection.drop()
      case 2:
        // The first stream's RESUME: held at the upgrade.
        release.wait()
        connection.upgrade()
        _ = connection.readHandshake()
        connection.waitUntilClosed()
      default:
        connection.serve()
      }
    }
    let (session, link) = sharedLinkPane(server)
    defer {
      session.close()
      link.close()
    }
    _ = try await bounded { try await session.connect() }
    drop.open()
    #expect(await eventually { server.logged("data 2 requested") })
    try await bounded { await session.restartStream() }
    #expect(await eventually { server.logged("data 3 snapshot sent") })
    #expect(await eventually { await session.liveAttempt() == 2 })
    release.open()
    #expect(await eventually { server.logged("data 2 closed") })
    #expect(server.logged("data 2 closed before a handshake"))
    #expect(!server.logged("data 2 resume"))
    #expect(session.diagnostics()["data_resume"] == nil)
    #expect(try await bounded { await session.liveAttempt() } == 2)
  }

  // MARK: C

  /// The pane (the link's last user) closes while the link's first attach waits: the late attach
  /// does not put a control connection on the closed link.
  @Test func aLinkClosedDuringItsAttachTakesNoControl() async throws {
    let server = try RexMockServer()
    defer { server.stop() }
    server.setPolicy { $0.method == "session.attach" ? .hold : .answer }
    let session = RexRemoteSession(socketPath: server.path, target: RexTarget(sessionID: "session:a"))
    let link = session.link
    let connecting = Task { try await session.connect() }
    #expect(await eventually { !server.requests("session.attach").isEmpty })
    session.close()
    #expect(await eventually { !link.isUsable })
    try #require(server.requests("session.attach").first)
      .answer(.ok(RexMockServer.defaultAnswer("session.attach", connection: 1)))
    let result = await finished(connecting)
    if result == nil { Issue.record("connect still waits") }
    if case .success = result { Issue.record("connect succeeded on a closed pane") }
    #expect(link.state.withLock { $0.control == nil })
    #expect(await eventually { server.logged("control 1 closed") })
  }
}

/// Closing (second review, D to F) and the control connection (G), against `RexMockServer`.
@Suite("Rex stream closing")
struct RexStreamClosingTests {
  // MARK: D and H

  /// Closed after WELCOME, in the middle of the snapshot: the socket closes and the restore ends.
  @Test func closingDuringTheSnapshotEndsTheAttempt() async throws {
    let server = try RexMockServer()
    defer { server.stop() }
    server.setData(partialSnapshot)
    let (session, link) = sharedLinkPane(server)
    defer { link.close() }
    let connecting = Task { try await session.connect() }
    #expect(await eventually { server.logged("data 1 partial snapshot sent") })
    session.close()
    #expect(await eventually { server.logged("data 1 closed") })
    await expectClosedWhileOpening(connecting)
    #expect(link.state.withLock { $0.handlers.isEmpty })
    #expect(try await bounded { await session.attemptCount() } == 0)
  }

  /// The same while the attempt is opening a RESUME connection: that one is the attempt's
  /// socket too, so close closes it at once.
  @Test func closingDuringAResumeInTheSnapshotClosesThatSocket() async throws {
    let server = try RexMockServer()
    defer { server.stop() }
    server.setData { connection in
      guard connection.index == 1 else {
        // Held at the upgrade until the client gives up on it.
        return connection.waitUntilClosed()
      }
      connection.upgrade()
      _ = connection.readHandshake()
      connection.welcome()
      connection.sendSnapshot(prefix: 16)
      connection.drop()
    }
    let (session, link) = sharedLinkPane(server)
    defer { link.close() }
    let connecting = Task { try await session.connect() }
    #expect(await eventually { server.logged("data 2 requested") })
    session.close()
    // Well before the 5 s connect timeout.
    #expect(await eventually(timeout: .seconds(3)) { server.logged("data 2 closed") })
    await expectClosedWhileOpening(connecting)
  }

  /// Cancelling the task that connects closes its attempt too.
  @Test func cancellingTheConnectDuringTheSnapshotEndsTheAttempt() async throws {
    let server = try RexMockServer()
    defer { server.stop() }
    server.setData(partialSnapshot)
    let (session, link) = sharedLinkPane(server)
    defer { link.close() }
    let connecting = Task { try await session.connect() }
    #expect(await eventually { server.logged("data 1 partial snapshot sent") })
    connecting.cancel()
    #expect(await eventually { server.logged("data 1 closed") })
    await expectClosedWhileOpening(connecting)
    #expect(try await bounded { await session.closed })
  }

  // MARK: E

  /// `close()` twice: one `session.disown_block`, one release of the pane's count.
  @Test func closingTwiceDisownsOnce() async throws {
    let server = try RexMockServer()
    defer { server.stop() }
    server.setPolicy { $0.method == "session.disown_block" ? .hold : .answer }
    let (session, link) = sharedLinkPane(server, ownership: .take)
    defer { link.close() }
    _ = try await bounded { try await session.connect() }
    session.close()
    session.close()
    #expect(await eventually { server.requests("session.disown_block").count == 1 })
    #expect(try await bounded { await session.closed })
    // Room for a second disown to arrive, were one sent.
    try await Task.sleep(for: .milliseconds(300))
    #expect(server.requests("session.disown_block").count == 1)
    try #require(server.requests("session.disown_block").first).answer(.ok(.object([:])))
    #expect(await eventually {
      link.state.withLock { $0.references == 1 && $0.handlers.isEmpty }
    })
  }

  // MARK: F

  /// Closed while the first connect waits; it then fails with an ordinary error: nothing shows.
  @Test func aFailureAfterCloseShowsNothing() async throws {
    let server = try RexMockServer()
    defer { server.stop() }
    server.setPolicy { $0.method == "data.connect" ? .hold : .answer }
    let (session, link) = sharedLinkPane(server)
    defer { link.close() }
    let shown = Mutex([String]())
    try session.start { event in
      switch event {
      case .frame: shown.withLock { $0.append("frame") }
      case let .error(message): shown.withLock { $0.append(message) }
      default: break
      }
    }
    #expect(await eventually { !server.requests("data.connect").isEmpty })
    session.close()
    #expect(try await bounded { await session.closed })
    try #require(server.requests("data.connect").first).answer(.error("not_found"))
    let connectTask = try await bounded { await session.connectTask }
    if let task = connectTask {
      #expect(await finished(Task<Void, Error> { await task.value }) != nil)
    }
    try await bounded { await session.drain() }
    #expect(shown.withLock { $0 }.isEmpty)
  }

  // MARK: G

  /// `own_block` and a resize wait when the control connection drops: their failures are not
  /// answers, and both are sent again on the resumed connection.
  @Test func aClaimAndResizeLostWithTheControlAreSentAgain() async throws {
    let server = try RexMockServer()
    defer { server.stop() }
    let held: Set = ["session.own_block", "com.superlogical.terminal.resize"]
    server.setPolicy { $0.connection == 1 && held.contains($0.method) ? .hold : .answer }
    let (session, link) = sharedLinkPane(server, ownership: .take)
    defer {
      session.close()
      link.close()
    }
    let errors = Mutex([String]())
    try session.start { event in
      if case let .error(message) = event { errors.withLock { $0.append(message) } }
    }
    #expect(await eventually { !server.requests("session.own_block").isEmpty })
    session.resize(columns: 30, rows: 6, cellWidth: 8, cellHeight: 16)
    #expect(await eventually { !server.requests("com.superlogical.terminal.resize").isEmpty })
    link.dropControl()
    #expect(await eventually {
      let again = server.requests.filter { $0.connection == 2 }.map(\.method)
      return again.contains("session.own_block") && again.contains("com.superlogical.terminal.resize")
    })
    #expect(link.diagnostics()["control_resumed"] == 1)
    #expect(await eventually { session.diagnostics()["owner"] == 1 })
    #expect(errors.withLock { $0 }.isEmpty)
  }
}

private let terminalWrite = "com.superlogical.terminal.write"

// MARK: - Helpers

/// WELCOME and part of the snapshot, then wait for the client to close.
private let partialSnapshot: @Sendable (MockDataConnection) -> Void = { connection in
  connection.upgrade()
  _ = connection.readHandshake()
  connection.welcome()
  connection.sendSnapshot(prefix: 16)
  connection.waitUntilClosed()
}

private func expectClosedWhileOpening(_ connecting: Task<RexAttachment, Error>) async {
  guard let result = await finished(connecting) else {
    Issue.record("connect still waits")
    return
  }
  guard case let .failure(RexError.connectionClosed(what)) = result else {
    Issue.record("expected connectionClosed, got \(result)")
    return
  }
  #expect(what == RexRemoteSession.closedWhileOpening)
}

extension RexRemoteSession {
  /// Runs after everything already queued on the actor.
  fileprivate func drain() {}

  fileprivate func liveAttempt() -> Int? {
    currentAttempt
  }

  fileprivate func attemptCount() -> Int {
    attempts.count
  }

  /// The write in flight (its byte count, 0 for none) and what waits behind it.
  fileprivate func inputState() -> String {
    "\(writes.inFlight ?? 0):\(String(bytes: writes.pending, encoding: .utf8) ?? "?")"
  }
}
