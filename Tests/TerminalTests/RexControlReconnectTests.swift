import Foundation
import Synchronization
@testable import TerminalSession
import Testing

/// The control connection's reconnect and the end of a stream, against `RexMockServer` (third
/// review, findings 1, 2, 3, 6 and 9). Where the order of the pane's jobs matters, the test holds
/// the pane's queue while the link reconnects.
@Suite("Rex control reconnect")
struct RexControlReconnectTests {
  private let write = "com.superlogical.terminal.write"

  // MARK: 1

  /// A write queued while control 1 drops goes on control 2. The late `.connectionLost` of
  /// control 1 does not give it up, and its answer completes only it.
  @Test func aWriteOnTheResumedControlOutlivesTheOldLoss() async throws {
    let server = try RexMockServer()
    defer { server.stop() }
    server.setPolicy { [write] in $0.connection == 2 && $0.method == write && $0.writeData == "A" ? .hold : .answer }
    let (session, link) = sharedLinkPane(server)
    defer {
      session.close()
      link.close()
    }
    _ = try await bounded { try await session.connect() }
    let gate = MockGate()
    await session.hold(until: gate)
    session.send(Data("A".utf8))
    link.dropControl()
    // Reconnected and announced: both events wait behind A on the pane's queue.
    #expect(await eventually { server.requests("session.view").contains { $0.connection == 2 } })
    gate.open()
    #expect(await eventually { server.logged("request \(write) A") })
    session.send(Data("B".utf8))
    #expect(try await bounded { await session.inputState() } == "1:B")
    try #require(server.requests(write).first).answer(.ok(.object([:])))
    #expect(await eventually { server.logged("reply \(write) B") })
    let writes = server.log.filter { $0.contains(write) }
    #expect(writes == ["A", "B"].flatMap { ["request \(write) \($0)", "reply \(write) \($0)"] })
    #expect(server.requests(write).allSatisfy { $0.connection == 2 })
    #expect(session.diagnostics()["abandoned_write"] == nil)
  }

  // MARK: 2

  /// The claim sent again on the resumed control gets no answer: queued input and the size go
  /// anyway.
  @Test func inputAndSizeDoNotWaitForTheClaim() async throws {
    let server = try RexMockServer()
    defer { server.stop() }
    let resize = "com.superlogical.terminal.resize"
    server.setPolicy { [write] request in
      if request.method == "session.own_block" { return .hold }
      let heldOnFirst = request.method == resize || (request.method == write && request.writeData == "A")
      return request.connection == 1 && heldOnFirst ? .hold : .answer
    }
    let (session, link) = sharedLinkPane(server, ownership: .take)
    defer {
      session.close()
      link.close()
    }
    try session.start { _ in }
    #expect(await eventually { !server.requests("session.own_block").isEmpty })
    session.resize(columns: 30, rows: 6, cellWidth: 8, cellHeight: 16)
    #expect(await eventually { server.requests(resize).contains { $0.connection == 1 } })
    session.send(Data("A".utf8))
    #expect(await eventually { server.logged("request \(write) A") })
    session.send(Data("B".utf8))
    #expect(try await bounded { await session.inputState() } == "1:B")
    link.dropControl()
    #expect(await eventually {
      let second = server.requests.filter { $0.connection == 2 }
      return second.contains { $0.writeData == "B" } && second.contains { $0.method == resize }
    })
    let claims = server.requests("session.own_block").filter { $0.connection == 2 }
    #expect(claims.count <= 1)
    #expect(!server.logged("reply session.own_block"))
  }

  // MARK: 3

  /// Two resumes while a claim is out: one `own_block` at a time, on the newest control.
  @Test func twoReconnectsClaimOnce() async throws {
    let server = try RexMockServer()
    defer { server.stop() }
    server.setPolicy { $0.method == "session.own_block" ? .hold : .answer }
    let (session, link) = sharedLinkPane(server, ownership: .take)
    defer {
      session.close()
      link.close()
    }
    try session.start { _ in }
    #expect(await eventually { !server.requests("session.own_block").isEmpty })
    let gate = MockGate()
    await session.hold(until: gate)
    link.dropControl()
    #expect(await eventually { server.requests("session.view").contains { $0.connection == 2 } })
    link.dropControl()
    #expect(await eventually { server.requests("session.view").contains { $0.connection == 3 } })
    gate.open()
    #expect(await eventually { server.requests("session.own_block").contains { $0.connection == 3 } })
    try await bounded { await session.drain() }
    try #require(server.requests("session.own_block").first { $0.connection == 3 })
      .answer(.ok(RexMockServer.defaultAnswer("session.own_block", connection: 3)))
    #expect(await eventually { session.diagnostics()["owner"] == 1 })
    try await bounded { await session.drain() }
    let claims = server.requests("session.own_block").map(\.connection)
    #expect(claims == [1, 3])
  }

  // MARK: 9

  /// The connecting task is cancelled after opening passed its last check: too late, the stream
  /// is installed and stays live.
  @Test func aCancelAfterOpeningSucceededKeepsTheStream() async throws {
    let server = try RexMockServer()
    defer { server.stop() }
    server.setPolicy { $0.method == "session.attach" ? .hold : .answer }
    let live = MockGate()
    server.setData { connection in
      connection.upgrade()
      _ = connection.readHandshake()
      connection.welcome()
      connection.sendSnapshot()
      live.wait()
      connection.send(Data("\r\nlive-bytes".utf8))
      connection.waitUntilClosed()
    }
    let (session, link) = sharedLinkPane(server)
    defer {
      session.close()
      link.close()
    }
    let connecting = Mutex<Task<RexAttachment, Error>?>(nil)
    try await bounded { await session.setOpenedForTesting { connecting.withLock { $0 }?.cancel() } }
    let task = Task { try await session.connect() }
    connecting.withLock { $0 = task }
    #expect(await eventually { !server.requests("session.attach").isEmpty })
    try #require(server.requests("session.attach").first)
      .answer(.ok(RexMockServer.defaultAnswer("session.attach", connection: 1)))
    let result = try #require(await finished(task))
    _ = try result.get()
    #expect(task.isCancelled)
    try await bounded { await session.drain() }
    #expect(try await bounded { await session.liveAttempt() } == 1)
    live.open()
    #expect(await eventually { session.currentFrame()?.plainText.contains("live-bytes") == true })
  }

  // MARK: 6

  /// A RESUME is refused for good (REJECT 0x07) and the server leaves the connection open: the
  /// attempt is closed and forgotten all the same.
  @Test func aStreamThatEndsForGoodIsClosed() async throws {
    let server = try RexMockServer()
    defer { server.stop() }
    server.setData { connection in
      connection.upgrade()
      guard connection.readHandshake() == .hello else {
        connection.reject(0x07)
        return connection.waitUntilClosed()
      }
      connection.welcome()
      connection.sendSnapshot()
      connection.drop()
    }
    let (session, link) = sharedLinkPane(server)
    defer {
      session.close()
      link.close()
    }
    let errors = Mutex([String]())
    _ = try await bounded {
      try await session.connect { event in
        if case let .error(message) = event { errors.withLock { $0.append(message) } }
      }
    }
    #expect(await eventually { errors.withLock { $0.contains { $0.contains("rejected") } } })
    #expect(await eventually { server.logged("data 2 closed") })
    #expect(try await bounded { await session.attemptCount() } == 0)
    #expect(try await bounded { await session.liveAttempt() } == nil)
  }
}

/// Fourth review, findings 1 and 2: a claim task that starts late, and a control connection that
/// breaks the protocol.
@Suite("Rex claim reservation")
struct RexClaimReservationTests {
  /// The claim task a reconnect reserved starts late, after another reconnect: it sends once,
  /// on the newest control, and the second reconnect sends nothing of its own (fourth review,
  /// finding 1).
  @Test func aClaimTaskThatStartsLateSendsOnce() async throws {
    let server = try RexMockServer()
    defer { server.stop() }
    server.setPolicy { $0.method == "session.own_block" && $0.connection == 1 ? .hold : .answer }
    let (session, link) = sharedLinkPane(server, ownership: .take)
    defer {
      session.close()
      link.close()
    }
    // The first claim task a reconnect starts waits for the test; any other starts now.
    let late = Mutex<(@Sendable () async -> Void)?>(nil)
    let reserved = Mutex(0)
    try await bounded {
      await session.setClaimTaskForTesting { run in
        let first = reserved.withLock { count -> Bool in
          count += 1
          return count == 1
        }
        if first {
          late.withLock { $0 = run }
        } else {
          Task { await run() }
        }
      }
    }
    let cleared = Mutex(0)
    try session.start { event in
      if case .status(nil) = event { cleared.withLock { $0 += 1 } }
    }
    #expect(await eventually { !server.requests("session.own_block").isEmpty })
    let gate = MockGate()
    await session.hold(until: gate)
    // Queued in this order: the claim lost with control 1, then the two reconnects.
    link.dropControl()
    #expect(await eventually { server.requests("session.view").contains { $0.connection == 2 } })
    link.dropControl()
    #expect(await eventually { server.requests("session.view").contains { $0.connection == 3 } })
    gate.open()
    #expect(await eventually { cleared.withLock { $0 } == 2 })
    try await bounded { await session.drain() }
    let run = try #require(late.withLock { $0 })
    try await bounded { await run() }
    try await bounded { await session.drain() }
    #expect(server.requests("session.own_block").map(\.connection) == [1, 3])
    #expect(session.diagnostics()["owner"] == 1)
    #expect(reserved.withLock { $0 } == 1)
  }

  // MARK: Protocol violation

  /// Control 1 breaks the protocol while the claim and the size are out: both failures are shown
  /// (fourth review, finding 2), and both are sent again on control 2.
  @Test func aProtocolViolationIsShownAndSentAgain() async throws {
    let server = try RexMockServer()
    defer { server.stop() }
    let resize = "com.superlogical.terminal.resize"
    server.setPolicy { request in
      [resize, "session.own_block"].contains(request.method) && request.connection == 1 ? .hold : .answer
    }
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
    #expect(await eventually { server.requests(resize).contains { $0.connection == 1 } })
    try #require(server.requests(resize).first).violateProtocol()
    #expect(await eventually {
      let second = server.requests.filter { $0.connection == 2 }
      return second.contains { $0.method == resize } && second.contains { $0.method == "session.own_block" }
    })
    #expect(await eventually { session.diagnostics()["owner"] == 1 })
    let shown = errors.withLock { $0 }
    #expect(shown.contains { $0.hasPrefix("Rex own_block: protocol violation") })
    #expect(shown.contains { $0.hasPrefix("Rex resize: protocol violation") })
    #expect(shown.count == 2)
  }
}

/// Closing while a claim is out (PR #2 review): `disown_block` waits for the claim's task, so it
/// reaches the control connection after the `own_block` already sent, never before.
@Suite("Rex close after a claim")
struct RexCloseAfterClaimTests {
  private let own = "session.own_block"
  private let disown = "session.disown_block"

  /// No disown while the `own_block` sent before the close is unanswered.
  private func expectNoDisownYet(_ server: RexMockServer) async {
    #expect(await !eventually(timeout: .milliseconds(300)) { !server.requests(disown).isEmpty })
  }

  /// `start`'s claim is out when the pane closes: the disown goes after its answer.
  @Test func theDisownWaitsForTheClaimSent() async throws {
    let server = try RexMockServer()
    defer { server.stop() }
    server.setPolicy { [own] in $0.method == own ? .hold : .answer }
    let (session, link) = sharedLinkPane(server, ownership: .take)
    defer { link.close() }
    try session.start { _ in }
    #expect(await eventually { !server.requests(own).isEmpty })
    session.close()
    try await bounded { await session.drain() }
    await expectNoDisownYet(server)
    try #require(server.requests(own).first).answer(.ok(RexMockServer.defaultAnswer(own, connection: 1)))
    #expect(await eventually { !server.requests(disown).isEmpty })
    let order = server.log.filter { $0.contains("own_block") }
    #expect(order == ["request \(own)", "reply \(own)", "request \(disown)", "reply \(disown)"])
  }

  /// A reconnect's claim reserved through `claimTaskForTesting` has not started when the pane
  /// closes: the disown waits for it, and it sends nothing once closed.
  @Test func theDisownWaitsForAReservedClaimTask() async throws {
    let server = try RexMockServer()
    defer { server.stop() }
    server.setPolicy { [own] in $0.method == own && $0.connection == 1 ? .hold : .answer }
    let (session, link) = sharedLinkPane(server, ownership: .take)
    defer { link.close() }
    let late = Mutex<(@Sendable () async -> Void)?>(nil)
    try await bounded {
      await session.setClaimTaskForTesting { run in late.withLock { $0 = run } }
    }
    try session.start { _ in }
    #expect(await eventually { !server.requests(own).isEmpty })
    // Control 1's claim is lost with it; the reconnect reserves the claim again.
    link.dropControl()
    #expect(await eventually { late.withLock { $0 } != nil })
    session.close()
    try await bounded { await session.drain() }
    await expectNoDisownYet(server)
    let run = try #require(late.withLock { $0 })
    try await bounded { await run() }
    #expect(await eventually { !server.requests(disown).isEmpty })
    #expect(server.requests(own).map(\.connection) == [1])
  }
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

  fileprivate func inputState() -> String {
    "\(writes.inFlight ?? 0):\(String(bytes: writes.pending, encoding: .utf8) ?? "?")"
  }

  fileprivate func setClaimTaskForTesting(_ start: @escaping @Sendable (_ run: @escaping @Sendable () async -> Void)
    -> Void) {
    claimTaskForTesting = start
  }

  fileprivate func setOpenedForTesting(_ hook: @escaping @Sendable () -> Void) {
    openedForTesting = hook
  }

  /// Holds the pane's queue until `gate` opens; returns once the hold has begun.
  nonisolated fileprivate func hold(until gate: MockGate) async {
    let started = Mutex(false)
    enqueue { _ in
      started.withLock { $0 = true }
      gate.wait()
    }
    _ = await eventually { started.withLock { $0 } }
  }
}
