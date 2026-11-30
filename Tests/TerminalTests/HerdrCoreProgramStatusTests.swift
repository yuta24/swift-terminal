import Foundation
import Synchronization
@testable import TerminalSession
import Testing

extension HerdrCoreSessionTests {
  @Test func coreProgramStatusSurvivesReattachAndIgnoresMirrorReports() async throws {
    let server = try HCMockServer()
    defer { server.stop() }
    let scheduler = ManualProgramStatusScheduler()
    let (session, events) = try pane(server, scheduleProgramStatus: scheduler.schedule)
    defer { session.close() }
    try #require(await eventually { events.shows("observer-3") })

    let status = #"{"reported":true,"status":{"state":"working","app":"builder","progress":40},"records":{"#
      + #""build":{"state":"blocked","kind":"permission","msg":"Apply?"}}}"#
    let live = #"{"method":"event","params":{"terminal":"t7","type":"status","data":\#(status)}}"#
    server.emit(.data, on: 1, Data((live + "\n").utf8))
    try #require(await eventually { scheduler.hasPendingJobs })
    await session.runProgramStatusTimers(scheduler)
    let original = try #require(events.state.withLock { $0.programStatuses.last })
    #expect(original.root?.progress == 40)
    #expect(original.children == [.init(id: "build", state: .blocked, kind: .permission,
                                        app: "builder", message: "Apply?")])
    server.emit(.data, on: 3, Data("\u{1b}]7501;state=error:app=mirror\u{7}mirror bytes".utf8))
    try #require(await eventually { events.shows("mirror bytes") })
    let hasMirrorCallback = await session.screenHasProgramStatus
    #expect(!hasMirrorCallback)

    let terminal = try JSONValue.parse(Data(status.utf8)).object ?? [:]
    let snapshot = JSONValue.object(terminal.merging(["address": .string("t7")]) { first, _ in first })
    server.state.withLock { $0.options.terminalSnapshots = [snapshot] }
    server.state.withLock { $0.sockets.first }?.drop()
    try #require(await eventually { events.shows("observer-6") })
    // The subscribe snapshot is handled before observer output. Run any timer it started.
    await session.runProgramStatusTimers(scheduler)
    #expect(events.state.withLock { $0.programStatuses } == [original])

    let (newSession, newEvents) = try pane(server)
    defer { newSession.close() }
    try #require(await eventually { newEvents.state.withLock { $0.programStatuses.last?.root?.progress == 40 } })
    #expect(newEvents.state.withLock { $0.programStatuses.last?.children } == original.children)

    let clear = #"{"method":"missed","params":{"terminals":["#
      + #"{"address":"t7","reported":true,"status":null,"records":{}}]}}"#
    server.emit(.data, on: 4, Data((clear + "\n").utf8))
    try #require(await eventually { scheduler.hasPendingJobs })
    await session.runProgramStatusTimers(scheduler)
    #expect(events.state.withLock { $0.programStatuses.count == 2 })
    #expect(events.state.withLock { $0.programStatuses.last?.root } == nil)
    #expect(events.state.withLock { $0.programStatuses.last?.children.isEmpty } == true)
  }

  @Test func liveStatusPreservesDismissalsUntilTheRecordChanges() async throws {
    let server = try HCMockServer()
    defer { server.stop() }
    let scheduler = ManualProgramStatusScheduler()
    let (session, events) = try pane(server, scheduleProgramStatus: scheduler.schedule)
    defer { session.close() }
    try #require(await eventually { events.shows("observer-3") })

    let first = coreStatusLine(progress: 40, message: "Finished")
    server.emit(.data, on: 1, Data(first.utf8))
    try #require(await eventually { scheduler.hasPendingJobs })
    await session.runProgramStatusTimers(scheduler)
    var acknowledged = try #require(events.state.withLock { $0.programStatuses.last })
    #expect(acknowledged.children.map(\.state) == [.done, .error])
    let didAcknowledge = acknowledged.acknowledgeFinished()
    #expect(didAcknowledge)

    let marker = #"{"method":"event","params":{"terminal":"t7","type":"size","data":{"cols":64,"rows":8}}}"# + "\n"
    server.emit(.data, on: 1, Data((first + marker).utf8))
    try #require(await eventually { await session.reportedSize?.0 == 64 })
    await session.runProgramStatusTimers(scheduler)
    #expect(events.state.withLock { $0.programStatuses.count == 1 })

    server.emit(.data, on: 1, Data(coreStatusLine(progress: 50, message: "Finished").utf8))
    try #require(await eventually { scheduler.hasPendingJobs })
    await session.runProgramStatusTimers(scheduler)
    var progressUpdate = try #require(events.state.withLock { $0.programStatuses.last })
    progressUpdate.retainAcknowledgements(from: acknowledged)
    #expect(progressUpdate.root?.progress == 50)
    #expect(progressUpdate.children.isEmpty)

    server.emit(.data, on: 1, Data(coreStatusLine(progress: 50, message: "Finished again").utf8))
    try #require(await eventually { scheduler.hasPendingJobs })
    await session.runProgramStatusTimers(scheduler)
    var changed = try #require(events.state.withLock { $0.programStatuses.last })
    changed.retainAcknowledgements(from: progressUpdate)
    #expect(changed.children == [.init(id: "job", state: .done, message: "Finished again")])
  }

  @Test func coreProgramStatusFollowsTheCoreAfterExit() async throws {
    let server = try HCMockServer()
    defer { server.stop() }
    let (session, events) = try pane(server)
    defer { session.close() }
    try #require(await eventually { events.shows("observer-3") })

    let prefix = #"{"method":"event","params":{"terminal":"t7","type":"status","data":"#
    let status = #"{"reported":true,"status":{"state":"working"},"records":{"#
      + #""job":{"state":"done"},"test":{"state":"error"}}}"#
    server.emit(.data, on: 1, Data((prefix + status + "}}\n").utf8))
    try #require(await eventually { events.state.withLock { $0.programStatuses.last?.children.count == 2 } })
    let exit = #"{"reason":"exited","exit_code":0,"finished_ms":123}"#
    server.emit(.close, on: 3, Data(exit.utf8))
    try #require(await eventually { events.state.withLock { $0.exits == [0] } })
    #expect(events.state.withLock { $0.programStatuses.last?.root?.state == .working })

    let empty = #"{"reported":true,"status":null,"records":{}}"#
    server.emit(.data, on: 1, Data((prefix + empty + "}}\n").utf8))
    try #require(await eventually { events.state.withLock { $0.programStatuses.count == 2 } })
    #expect(events.state.withLock { $0.programStatuses.last?.root } == nil)
    #expect(events.state.withLock { $0.programStatuses.last?.children.isEmpty } == true)
  }

  private func coreStatusLine(progress: Int, message: String) -> String {
    let prefix = #"{"method":"event","params":{"terminal":"t7","type":"status","data":"#
    let root = #"{"reported":true,"status":{"state":"working","progress":\#(progress)},"records":{"#
    let children = #""job":{"state":"done","msg":"\#(message)"},"test":{"state":"error"}}}}}"#
    return prefix + root + children + "\n"
  }
}

extension HerdrCoreSession {
  fileprivate var screenHasProgramStatus: Bool {
    screen?.programStatus != nil
  }

  fileprivate func runProgramStatusTimers(_ scheduler: ManualProgramStatusScheduler) {
    scheduler.runPending()
  }
}

private final class ManualProgramStatusScheduler: Sendable {
  private let jobs = Mutex<[@Sendable () -> Void]>([])

  var hasPendingJobs: Bool {
    jobs.withLock { !$0.isEmpty }
  }

  func schedule(_ delay: DispatchTimeInterval, _ work: @escaping @Sendable () -> Void) {
    #expect(delay == .milliseconds(100))
    jobs.withLock { $0.append(work) }
  }

  func runPending() {
    let pending = jobs.withLock { jobs in
      let pending = jobs
      jobs.removeAll()
      return pending
    }
    for job in pending {
      job()
    }
  }
}
