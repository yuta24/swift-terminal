import Foundation
@testable import TerminalSession
import Testing

extension HerdrCoreSessionTests {
  enum ChannelFault: CaseIterable {
    case event, resize, reason, unknownKind, longEvent, wideGrid, tallGrid

    func inject(into server: HCMockServer) {
      switch self {
      case .event: server.emit(.data, on: 1, Data("{bad}\n".utf8))
      case .resize: server.emit(.resize, on: 3, Data([1, 0, 1]))
      case .reason: server.emit(.close, on: 2, Data("{bad}".utf8))
      case .unknownKind: server.emit(.init(rawValue: 231), on: 3, Data([0xAB]))
      case .longEvent:
        // A valid JSON line, one byte over the limit. Its newline fits in the last DATA.
        var line = Data(#"{"method":"heartbeat"}"#.utf8)
        line.append(Data(repeating: 32, count: HCFrame.limit - line.count))
        server.emit(.data, on: 1, line)
        server.emit(.data, on: 1, Data([32, 10]))
      case .wideGrid: server.emit(.resize, on: 3, Data([1, 16, 1, 0]))
      case .tallGrid: server.emit(.resize, on: 3, Data([1, 0, 1, 16]))
      }
    }
  }

  @Test(arguments: ChannelFault.allCases)
  func channelFailureLeavesSiblingUsable(_ fault: ChannelFault) async throws {
    let server = try HCMockServer()
    defer { server.stop() }
    let (first, events) = try pane(server)
    defer { first.close() }
    try #require(await eventually { events.shows("observer-3") })
    let (sibling, survivor) = try pane(server)
    defer { sibling.close() }
    try #require(await eventually { survivor.shows("observer-6") })
    fault.inject(into: server)
    try #require(await eventually { events.state.withLock { !$0.errors.isEmpty } })
    if fault == .wideGrid || fault == .tallGrid {
      #expect(events.state.withLock { $0.errors.last?.contains("4096") == true })
    }
    let openChannels: [UInt32] = fault == .reason ? [1, 3] : [1, 2, 3]
    try #require(await eventually { openChannels.allSatisfy { !server.received(.close, on: $0).isEmpty } })
    if fault == .reason { #expect(server.received(.close, on: 2).isEmpty) }
    server.emit(.data, on: 6, Data("survived".utf8))
    try #require(await eventually { survivor.shows("survived") })
    sibling.send(Data([17]))
    try #require(await eventually { server.received(.data, on: 5) == [Data([17])] })
    #expect(survivor.state.withLock { $0.errors.isEmpty })
    #expect(server.state.withLock { $0.accepted } == 1)
  }

  @Test(arguments: [false, true])
  func framingAndControlErrorsEndTheConnection(badHeader: Bool) async throws {
    let server = try HCMockServer()
    defer { server.stop() }
    let (first, events) = try pane(server)
    defer { first.close() }
    try #require(await eventually { events.shows("observer-3") })
    let (second, other) = try pane(server)
    defer { second.close() }
    try #require(await eventually { other.shows("observer-6") })
    if badHeader {
      // The declared length exceeds 16 MiB. No payload is necessary.
      server.state.withLock { $0.sockets.first }?.write(Data([3, 0, 0, 0, 0, 1, 0, 0, 1]))
    } else {
      server.emit(.init(rawValue: 231), on: 0, Data())
    }
    try #require(await eventually {
      events.state.withLock { !$0.errors.isEmpty } && other.state.withLock { !$0.errors.isEmpty }
    })
    try #require(await eventually { server.state.withLock { $0.sockets.isEmpty } })
  }

  @Test func excessiveLocalSizeBeforeStartIsReported() async throws {
    let server = try HCMockServer()
    defer { server.stop() }
    let reference = HerdrCoreReference(socketPath: server.path, terminal: "t7", label: "test")
    let session = HerdrCoreSession(reference: reference)
    defer { session.close() }
    let events = HCEvents()
    session.resize(columns: Int.max, rows: 24, cellWidth: 8, cellHeight: 16)
    session.focus(true)
    try session.start(receive: events.record)
    try #require(await eventually { events.state.withLock { $0.errors.last?.contains("4096") == true } })
    #expect(server.state.withLock { $0.accepted } == 0)
  }

  @Test func attachTimeoutReleasesLateAllocationOnly() async throws {
    let server = try HCMockServer()
    defer { server.stop() }
    let (sibling, survivor) = try pane(server)
    defer { sibling.close() }
    try #require(await eventually { survivor.shows("observer-3") })
    server.state.withLock { $0.options.holdObserver = true }
    let (slow, events) = try pane(server)
    defer { slow.close() }
    try #require(await eventually { server.state.withLock { $0.held != nil } })
    server.state.withLock { $0.options.holdObserver = false }
    try #require(await eventually(timeout: .seconds(15)) {
      events.state.withLock { $0.statuses.contains { $0.contains("terminal.attach") } }
    })
    server.state.withLock { $0.held }?()
    try #require(await eventually { [4, 5, 6].allSatisfy { !server.received(.close, on: UInt32($0)).isEmpty } })
    try #require(await eventually { events.shows("observer-9") })
    sibling.send(Data([17]))
    try #require(await eventually { server.received(.data, on: 2) == [Data([17])] })
    #expect(server.state.withLock { $0.accepted } == 1)
  }

  @Test(.timeLimit(.minutes(1))) func helloTimeoutPrecedesRPCDispatch() async throws {
    let server = try HCMockServer()
    let gate = MockGate()
    defer { gate.open()
      server.stop()
    }
    server.state.withLock { $0.options.helloGate = gate }
    do {
      _ = try await HerdrCoreBrowser.list(path: server.path)
      Issue.record("Expected the hello handshake to time out")
    } catch HCError.disconnected {}
    #expect(server.state.withLock { $0.methods.isEmpty && $0.accepted == 1 })
  }

  @Test(.timeLimit(.minutes(1))) func listTimeoutLeavesPaneUsableAfterLateReply() async throws {
    let server = try HCMockServer()
    defer { server.stop() }
    let (session, events) = try pane(server)
    defer { session.close() }
    try #require(await eventually { events.shows("observer-3") })
    server.state.withLock { $0.options.holdMethod = "terminal.list" }
    do {
      _ = try await HerdrCoreBrowser.list(path: server.path)
      Issue.record("Expected terminal.list to time out")
    } catch {
      #expect(String(describing: error).contains("timed out: terminal.list"))
    }
    server.state.withLock { $0.held }?()
    server.emit(.data, on: 3, Data("after timeout".utf8))
    try #require(await eventually { events.shows("after timeout") })
    #expect(server.state.withLock { $0.accepted } == 1)
    #expect(server.received(.close, on: 4).isEmpty)
  }

  @Test(arguments: [false, true])
  func closedInputChannelCanBeReusedBeforeObserverDrains(withReason: Bool) async throws {
    let server = try HCMockServer()
    defer { server.stop() }
    let (first, events) = try pane(server)
    defer { first.close() }
    try #require(await eventually { events.shows("observer-3") })
    let reason = Data(#"{"reason":"exited","exit_code":0}"#.utf8)
    server.emit(.close, on: 2, withReason ? reason : Data())
    server.emit(.data, on: 3, Data("draining".utf8))
    try #require(await eventually { events.shows("draining") })
    server.state.withLock { $0.options.reuseChannel = 2 }
    let (next, nextEvents) = try pane(server)
    defer { next.close() }
    try #require(await eventually { nextEvents.shows("observer-6") })
    first.send(Data([1]))
    server.emit(.close, on: 3, reason)
    try #require(await eventually { events.state.withLock { $0.exits == [0] } })
    next.send(Data([2]))
    try #require(await eventually { server.received(.data, on: 5) == [Data([2])] })
    #expect(server.received(.data, on: 2).isEmpty)
    #expect(server.received(.close, on: 2).isEmpty)
    #expect(server.state.withLock { $0.accepted } == 1)
  }

  @Test(arguments: [false, true])
  func finishedAttachIsQuietOnlyDuringRestoration(restoring: Bool) async throws {
    let server = try HCMockServer()
    defer { server.stop() }
    server.state.withLock { $0.options.finished = true }
    let (session, events) = try pane(server, restoring: restoring)
    defer { session.close() }
    try #require(await eventually { events.state.withLock { $0.missing || !$0.errors.isEmpty } })
    #expect(events.state.withLock { $0.missing == restoring && $0.errors.isEmpty == restoring })
    try #require(await eventually { server.state.withLock { $0.sockets.isEmpty } })
  }
}
