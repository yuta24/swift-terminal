import Foundation
import GhosttyVt
import Synchronization
@testable import TerminalSession
import Testing

final class HCEvents: Sendable {
  struct State {
    var frame: TerminalFrame?
    var statuses = [String]()
    var errors = [String]()
    var missing = false
    var exits = [UInt32]()
    var programStatuses = [ProgramStatusRecords]()
  }

  let state = Mutex(State())
  func record(_ event: SessionEvent) {
    state.withLock {
      switch event {
      case let .frame(frame): $0.frame = frame
      case let .status(message): $0.statuses.append(message ?? "")
      case let .error(error): $0.errors.append(error)
      case .restoreTargetMissing: $0.missing = true
      case let .exited(code, _): $0.exits.append(code)
      case let .programStatus(records): $0.programStatuses.append(records)
      default: break
      }
    }
  }

  func shows(_ marker: String) -> Bool {
    state.withLock { $0.frame?.plainText.contains(marker) == true }
  }

  func hasStatus(_ text: String) -> Bool {
    state.withLock { $0.statuses.contains { $0.contains(text) } }
  }
}

extension HerdrCoreSession {
  fileprivate var screenIdentifier: ObjectIdentifier? {
    screen.map(ObjectIdentifier.init)
  }
}

struct HerdrCoreSessionTests {
  func pane(_ server: HCMockServer, restoring: Bool = false,
            scheduleProgramStatus: HerdrCoreSession
              .ProgramStatusScheduler? = nil) throws -> (HerdrCoreSession, HCEvents) {
    let events = HCEvents()
    let reference = HerdrCoreReference(socketPath: server.path, terminal: "t7", label: "shell")
    let session = HerdrCoreSession(
      reference: reference,
      restoring: restoring,
      scheduleProgramStatus: scheduleProgramStatus
    )
    try session.start(receive: events.record)
    return (session, events)
  }

  private var up: TerminalKeyInput {
    TerminalKeyInput(code: GHOSTTY_KEY_ARROW_UP.rawValue, modifiers: 0, consumedModifiers: 0,
                     text: "", unshifted: 0, action: GHOSTTY_KEY_ACTION_PRESS.rawValue, composing: false)
  }

  @Test func paintInputAndOrderedResize() async throws {
    let server = try HCMockServer()
    defer { server.stop() }
    let (session, events) = try pane(server)
    defer { session.close() }
    try #require(await eventually { events.shows("observer-3") })
    #expect(!events.shows("INPUT-COPY"))
    #expect(server.credited(2) == "INPUT-COPY".utf8.count)
    session.key(up)
    session.paste("abc")
    session.send(Data([0xFF, 13]))
    session.resize(columns: 52, rows: 12, cellWidth: 8, cellHeight: 16)
    session.focus(true)
    try #require(await eventually { server.received(.focus, on: 2).last == Data([1]) })
    #expect(server.received(.resize, on: 2).suffix(2) == [Data([52, 0, 12, 0]), Data([52, 0, 12, 0])])
    let encoded = Data("\u{1b}OA\u{1b}[200~abc\u{1b}[201~".utf8) + Data([255, 13])
    #expect(Data(server.received(.data, on: 2).joined()) == encoded)

    let size = #"{"method":"event","params":{"type":"size","terminal":"t7","data":{"cols":52,"rows":12}}}"# + "\n"
    server.emit(.data, on: 1, Data(size.utf8.prefix(10)))
    server.emit(.data, on: 1, Data(size.utf8.dropFirst(10)) + Data("{\"method\":\"heartbeat\"}\n".utf8))
    try #require(await eventually { await session.reportedSize?.0 == 52 })
    #expect(events.state.withLock { $0.frame?.columns } == 40)
    server.emit(.data, on: 3, Data("\u{1b}[?1049hALT\u{1b}]2;unfinished".utf8))
    server.emit(.resize, on: 3, Data([52, 0, 12, 0]))
    let repaint = Data((HCMockServer.reset + "\u{1b}[12;50HEND\u{1b}[6n").utf8)
    server.emit(.data, on: 3, repaint.prefix(3))
    server.emit(.data, on: 3, repaint.dropFirst(3))
    try #require(await eventually { events.shows("END") })
    #expect(events.state.withLock { $0.frame?.rows.last?.suffix(3).map(\.text) } == ["E", "N", "D"])
    #expect(!events.shows("ALT"))
    session.key(up)
    session.paste("plain")
    try #require(await eventually { server.received(.data, on: 2).last == Data("plain".utf8) })
    #expect(Data(server.received(.data, on: 2).joined()) == encoded + Data("\u{1b}[Aplain".utf8))
  }

  @Test func creditWindowAndOverflowRepaint() async throws {
    let server = try HCMockServer()
    defer { server.stop() }
    let (session, events) = try pane(server)
    defer { session.close() }
    try #require(await eventually { events.shows("observer-3") && server.credited(3) > 0 })
    let baseline = server.credited(3)
    let gate = MockGate()
    session.enqueue { _ in gate.wait() }
    defer { gate.open() }
    let window = 256 * 1024
    var pending = Data(repeating: 0, count: window)
    // Deliver only the window allowed by the peer. While the mirror is busy the core can
    // still receive credit for the interactive copy, and replaces the observer's backlog.
    var sent = 0
    func pump() {
      let available = window + server.credited(3) - baseline - sent
      let n = min(available, pending.count)
      guard n > 0 else { return }
      server.emit(.data, on: 3, pending.prefix(n))
      pending = pending.dropFirst(n)
      sent += n
    }
    pump()
    server.emit(.data, on: 2, Data(repeating: 0, count: window))
    pending.append(Data(repeating: 65, count: (4 << 20) + 1))
    if pending.count > 4 << 20 {
      pending = Data((HCMockServer.reset + "after overflow\u{1b}[?1000h").utf8)
    }
    try #require(await eventually { server.credited(2) >= window })
    pump()
    #expect(sent == window)
    #expect(server.credited(3) == baseline)
    gate.open()
    try #require(await eventually { server.credited(3) == baseline + window })
    pump()
    try #require(await eventually { events.shows("after overflow") })
    #expect(events.state.withLock { $0.frame?.mouseReporting } == true)
    session.key(up)
    try #require(await eventually { server.received(.data, on: 2).last == Data("\u{1b}[A".utf8) })
  }

  @Test func reconnectAndRemove() async throws {
    let server = try HCMockServer()
    defer { server.stop() }
    let (session, events) = try pane(server, restoring: true)
    defer { session.close() }
    try #require(await eventually { events.shows("observer-3") })
    server.state.withLock { $0.sockets.first }?.drop()
    try #require(await eventually { events.shows("observer-6") })
    #expect(!events.shows("observer-3"))
    #expect(events.state.withLock { $0.statuses.contains { $0.contains("再接続") } })
    let removed = #"{"method":"event","params":{"terminal":"t7","type":"removed","data":{}}}"# + "\n"
    server.emit(.data, on: 4, Data(removed.utf8))
    try #require(await eventually { events.state.withLock { !$0.errors.isEmpty } })
    #expect(!events.state.withLock { $0.missing })
    try #require(await eventually { server.state.withLock { $0.sockets.isEmpty } })
  }

  @Test func lateObserverIsDetachedWithoutClosingOtherPane() async throws {
    let server = try HCMockServer()
    defer { server.stop() }
    let (first, firstEvents) = try pane(server)
    defer { first.close() }
    try #require(await eventually { firstEvents.shows("observer-3") })
    server.state.withLock { $0.options.holdObserver = true }
    let (second, _) = try pane(server)
    try #require(await eventually { server.state.withLock { $0.held != nil } })
    second.close()
    try #require(await eventually { !server.received(.close, on: 5).isEmpty })
    server.state.withLock { $0.held }?()
    try #require(await eventually { !server.received(.close, on: 6).isEmpty })
    #expect(!server.received(.close, on: 4).isEmpty)
    #expect(server.state.withLock { $0.accepted } == 1)
    first.send(Data([42]))
    try #require(await eventually { server.received(.data, on: 2) == [Data([42])] })
    first.close()
    try #require(await eventually { server.state.withLock { $0.sockets.isEmpty } })
    #expect(server.state.withLock { !$0.methods.contains("terminal.kill") && !$0.methods.contains("terminal.rm") })
  }

  @Test func restoredPaneWaitsForCore() async throws {
    let path = FileManager.default.currentDirectoryPath + "/.build/r" + UUID().uuidString.prefix(6)
    let reference = HerdrCoreReference(socketPath: path, terminal: "t7", label: "saved")
    let session = HerdrCoreSession(reference: reference, restoring: true)
    let events = HCEvents()
    try session.start(receive: events.record)
    defer { session.close() }
    try #require(await eventually { events.state.withLock { $0.statuses.contains { $0.contains("hc server start") } } })
    let server = try HCMockServer(path: path)
    defer { server.stop() }
    try #require(await eventually { events.shows("observer-3") })
    #expect(events.state.withLock { $0.errors.isEmpty && !$0.missing && $0.statuses.last?.isEmpty == true })
  }

  @Test(arguments: [
    "exited",
    "holder_lost"
  ]) func finishedOutputDrainsBeforeExitAndRemoval(_ kind: String) async throws {
    let server = try HCMockServer()
    defer { server.stop() }
    let (session, events) = try pane(server)
    defer { session.close() }
    try #require(await eventually { events.shows("observer-3") })
    let reason = Data(#"{"reason":"\#(kind)","exit_code":7,"finished_ms":123}"#.utf8)
    server.emit(.close, on: 2, reason)
    server.emit(.data, on: 3, Data("final".utf8))
    server.emit(.close, on: 3, reason)
    try #require(await eventually { events.state.withLock { $0.exits == [7] } })
    #expect(events.shows("final"))
    server.emit(
      .data,
      on: 1,
      Data("{\"method\":\"event\",\"params\":{\"terminal\":\"t7\",\"type\":\"removed\"}}\n".utf8)
    )
    try #require(await eventually { events.state.withLock { !$0.errors.isEmpty } })
    try #require(await eventually { server.state.withLock { $0.sockets.isEmpty } })
  }

  @Test(arguments: [0, 1, 2]) func missingOrUnsupported(_ scenario: Int) async throws {
    let server = try HCMockServer()
    defer { server.stop() }
    server.state.withLock {
      $0.options.missing = scenario == 0
      $0.options.helloResize = scenario != 1
      $0.options.observerResize = scenario != 2
    }
    let (session, events) = try pane(server, restoring: true)
    defer { session.close() }
    try #require(await eventually {
      events.state.withLock { scenario == 0 ? $0.missing : $0.errors.contains { $0.contains("resize_notifications") } }
    })
    #expect(!events.shows("observer"))
    try #require(await eventually { server.state.withLock { $0.sockets.isEmpty } })
  }
}

extension HerdrCoreSessionTests {
  private func emitEvent(_ type: String, to server: HCMockServer, terminal: String = "t7") {
    let line = #"{"method":"event","params":{"terminal":"\#(terminal)","type":"\#(type)"}}"# + "\n"
    server.emit(.data, on: 1, Data(line.utf8))
  }

  private func emitSize(_ columns: Int, to server: HCMockServer) {
    let size = #"{"method":"event","params":{"terminal":"t7","type":"size","data":{"cols":\#(columns),"rows":8}}}"#
    server.emit(.data, on: 1, Data((size + "\n").utf8))
  }

  private func loseTerminal(on server: HCMockServer) {
    let reason = Data(#"{"reason":"signaled","finished_ms":null}"#.utf8)
    server.emit(.close, on: 2, reason)
    server.emit(.close, on: 3, reason)
  }

  @Test(arguments: [false, true]) func signaledTerminalReattaches(restartBeforeClose: Bool) async throws {
    let server = try HCMockServer()
    defer { server.stop() }
    let (session, events) = try pane(server)
    defer { session.close() }
    try #require(await eventually { events.shows("observer-3") })
    let originalScreen = try #require(await session.screenIdentifier)
    let reason = Data(#"{"reason":"signaled","signal":9,"finished_ms":null}"#.utf8)
    emitEvent("lost", to: server)
    server.emit(.close, on: 2, reason)
    if restartBeforeClose { emitEvent("restarted", to: server) }
    server.emit(.close, on: 3, reason)
    try #require(await eventually { events.hasStatus("端末の再起動を待っています") })
    if !restartBeforeClose {
      emitEvent("restarted", to: server, terminal: "t8")
      emitSize(42, to: server)
      try #require(await eventually { await session.reportedSize?.0 == 42 })
      #expect(server.state.withLock { $0.attachTargets } == ["t7", "t7"])
      emitEvent("restarted", to: server)
    }
    try #require(await eventually { events.shows("observer-6") })
    #expect(await session.screenIdentifier != originalScreen)
    #expect(!events.shows("observer-3"))
    #expect(events.state.withLock { $0.errors.isEmpty && $0.exits.isEmpty && $0.statuses.last?.isEmpty == true })
    #expect(server.state.withLock { $0.accepted } == 1)
    #expect(server.state.withLock { $0.attachTargets } == ["t7", "t7", "t7", "t7"])
    session.send(Data([42]))
    try #require(await eventually { server.received(.data, on: 5) == [Data([42])] })
  }

  @Test func serverStopReconnectsWhileKeptTerminalRestarts() async throws {
    let server = try HCMockServer()
    let (session, events) = try pane(server)
    var serverStopped = false
    defer {
      session.close()
      if !serverStopped { server.stop() }
    }
    try #require(await eventually { events.shows("observer-3") })
    let reason = Data(#"{"reason":"server_stop","finished_ms":null}"#.utf8)
    server.emit(.close, on: 2, reason)
    server.emit(.close, on: 3, reason)
    try #require(await eventually { events.hasStatus("再接続中") })
    server.stop()
    serverStopped = true

    let restarted = try HCMockServer(path: server.path, options: .init(unavailable: true))
    defer { restarted.stop() }
    try #require(await eventually { events.hasStatus("端末の再起動を待っています") })
    restarted.state.withLock { $0.options.unavailable = false }
    emitEvent("restarted", to: restarted)
    try #require(await eventually { events.shows("observer-5") })
    #expect(restarted.state.withLock { $0.attachTargets } == ["t7", "t7", "t7"])
    #expect(events.state.withLock { $0.errors.isEmpty && $0.exits.isEmpty && $0.statuses.last?.isEmpty == true })
  }

  @Test func removedWhileWaitingForRestartIsAnError() async throws {
    let server = try HCMockServer()
    defer { server.stop() }
    let (session, events) = try pane(server, restoring: true)
    defer { session.close() }
    try #require(await eventually { events.shows("observer-3") })
    let reason = Data(#"{"reason":"holder_lost","finished_ms":null}"#.utf8)
    server.emit(.close, on: 2, reason)
    server.emit(.close, on: 3, reason)
    try #require(await eventually { events.hasStatus("端末の再起動を待っています") })
    emitEvent("removed", to: server)
    try #require(await eventually { events.state.withLock { !$0.errors.isEmpty } })
    #expect(events.state.withLock { $0.exits.isEmpty && !$0.missing })
    try #require(await eventually { server.state.withLock { $0.sockets.isEmpty } })
    #expect(server.state.withLock { $0.attachTargets } == ["t7", "t7"])
  }

  @Test(arguments: [false, true]) func missedEventsResolveRestartWait(finished: Bool) async throws {
    let server = try HCMockServer()
    defer { server.stop() }
    let (session, events) = try pane(server)
    defer { session.close() }
    try #require(await eventually { events.shows("observer-3") })
    loseTerminal(on: server)
    try #require(await eventually { events.hasStatus("端末の再起動を待っています") })

    let state = finished ? "finished" : "live"
    let snapshot = #"{"method":"missed","params":{"terminals":[{"address":"t7","state":"\#(state)"}]}}"#
    server.emit(.data, on: 1, Data((snapshot + "\n").utf8))
    if finished {
      try #require(await eventually { events.state.withLock { $0.exits == [1] } })
      #expect(server.state.withLock { $0.attachTargets } == ["t7", "t7"])
    } else {
      try #require(await eventually { events.shows("observer-6") })
      #expect(events.state.withLock { $0.exits.isEmpty })
    }
  }
}

extension HerdrCoreSessionTests {
  @Test(arguments: ["server_stop", "host_shutdown"])
  func finishedTerminalDoesNotReconnectAfterShutdown(_ kind: String) async throws {
    let server = try HCMockServer()
    defer { server.stop() }
    let (session, events) = try pane(server)
    defer { session.close() }
    try #require(await eventually { events.shows("observer-3") })
    let reason = Data(#"{"reason":"\#(kind)","finished_ms":123}"#.utf8)
    server.emit(.close, on: 2, reason)
    server.emit(.close, on: 3, reason)
    try #require(await eventually { events.state.withLock { $0.exits == [1] } })

    // The events subscription stays active until disconnect. Its reported size
    // is cleared when the pane handles the disconnect.
    emitSize(42, to: server)
    try #require(await eventually { await session.reportedSize?.0 == 42 })
    let socket = try #require(server.state.withLock { $0.sockets.first })
    socket.drop()
    try #require(await eventually { await session.reportedSize == nil })
    #expect(!events.hasStatus("再接続中"))
    #expect(server.state.withLock { $0.attachTargets } == ["t7", "t7"])
  }

  @Test func finishedEventEndsRestartWait() async throws {
    let server = try HCMockServer()
    defer { server.stop() }
    let (session, events) = try pane(server)
    defer { session.close() }
    try #require(await eventually { events.shows("observer-3") })
    loseTerminal(on: server)
    try #require(await eventually { events.hasStatus("端末の再起動を待っています") })

    let finished = #"{"method":"event","params":{"terminal":"t7","type":"finished","data":{"exit_code":7}}}"#
    server.emit(.data, on: 1, Data((finished + "\n").utf8))
    try #require(await eventually { events.state.withLock { $0.exits == [7] && $0.statuses.last?.isEmpty == true } })
    #expect(server.state.withLock { $0.attachTargets } == ["t7", "t7"])
  }

  @Test func disconnectWhileWaitingForRestartReconnects() async throws {
    let server = try HCMockServer()
    defer { server.stop() }
    let (session, events) = try pane(server)
    defer { session.close() }
    try #require(await eventually { events.shows("observer-3") })
    loseTerminal(on: server)
    try #require(await eventually { events.hasStatus("端末の再起動を待っています") })

    let socket = try #require(server.state.withLock { $0.sockets.first })
    socket.drop()
    try #require(await eventually { events.shows("observer-6") })
    #expect(events.hasStatus("再接続中"))
    #expect(events.state.withLock { $0.exits.isEmpty && $0.statuses.last?.isEmpty == true })
    #expect(server.state.withLock { $0.accepted == 2 && $0.attachTargets == ["t7", "t7", "t7", "t7"] })
  }

  @Test func missedSnapshotWhileLiveDoesNotTriggerPrematureAttach() async throws {
    let server = try HCMockServer()
    defer { server.stop() }
    let (session, events) = try pane(server)
    defer { session.close() }
    try #require(await eventually { events.shows("observer-3") })
    let snapshot = #"{"method":"missed","params":{"terminals":[{"address":"t7","state":"live","reason":null}]}}"#
    server.emit(.data, on: 1, Data((snapshot + "\n").utf8))
    emitSize(42, to: server)
    try #require(await eventually { await session.reportedSize?.0 == 42 })

    // The observer's CLOSE arrives before the events stream reports the loss.
    loseTerminal(on: server)
    try #require(await eventually { events.hasStatus("端末の再起動を待っています") })
    emitSize(43, to: server)
    try #require(await eventually { await session.reportedSize?.0 == 43 })
    #expect(server.state.withLock { $0.attachTargets } == ["t7", "t7"])
    emitEvent("lost", to: server)
    emitEvent("restarted", to: server)
    try #require(await eventually { events.shows("observer-6") })
    #expect(server.state.withLock { $0.methods.count(where: { $0 == "events.subscribe" }) == 2 })
    #expect(server.state.withLock { $0.attachTargets } == ["t7", "t7", "t7", "t7"])
  }
}
