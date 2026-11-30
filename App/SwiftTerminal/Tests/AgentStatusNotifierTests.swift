import Foundation
import Terminal
import TerminalSession
import Testing
import UserNotifications

struct AgentStatusNotifierTests {
  @Test func windowModelPostsTheHighestPriorityVisibleRecordAndRemovesClosedPanes() throws {
    let model = WindowModel()
    let tab = try #require(model.selectedSessionID)
    model.splitLeaf(tab, direction: GHOSTTY_SPLIT_DIRECTION_RIGHT)
    let split = model.focusedLeaf(for: tab)
    var context = AgentNotificationPolicy.Context(
      isFocused: false, settings: .init(), origin: "Window 1 · Tab 1", tabName: "Work", paneName: "Shell"
    )
    let center = RecordingNotificationCenter()
    let time = ManualAgentNotificationClock()
    let notifier = AgentStatusNotifier(center: center, clock: time.clock) { _ in context }
    model.agentStatusNotifier = notifier

    var reports = ProgramStatusRecords()
    reports.report(.init(state: .working, app: "agent"))
    let blocked = ProgramStatusRecords.Record(id: "child", state: .blocked, kind: .permission, message: "Run command?")
    reports.report(blocked)
    model.updateProgramStatus(reports, for: split)
    time.advance(by: .seconds(4))
    reports.report(blocked)
    model.updateProgramStatus(reports, for: split)
    #expect(center.posts.count == 1)
    let splitTarget = AgentNotificationTarget(windowID: model.id, paneID: split)
    let request = try #require(center.posts.first)
    #expect(request.identifier == splitTarget.notificationID)
    #expect(AgentNotificationTarget(userInfo: request.content.userInfo) == splitTarget)
    #expect(request.content.title == "agent: Needs approval")
    #expect(request.content.body == "Run command?")
    #expect(request.content.subtitle == "Window 1 · Tab 1 · Work — Shell")
    #expect(request.content.sound == .default)
    #expect(request.trigger == nil)

    context.settings.playSound = false
    let rootTarget = AgentNotificationTarget(windowID: model.id, paneID: tab)
    model.updateProgramStatus(reports, for: tab)
    #expect(center.posts.last?.identifier == rootTarget.notificationID)
    #expect(center.posts.last?.content.sound == nil)

    model.closeSplitLeaf(split)
    #expect(center.removals == [splitTarget.notificationID])
    model.closeSession(tab)
    #expect(center.removals == [splitTarget.notificationID, rootTarget.notificationID])
  }

  @Test(arguments: [ProgramStatusRecords.Record.State.done, .error])
  func selectingPaneRemovesFinishedNotification(_ state: ProgramStatusRecords.Record.State) throws {
    let model = WindowModel()
    let pane = try #require(model.selectedSessionID)
    model.addSession()
    let otherPane = try #require(model.selectedSessionID)
    let center = RecordingNotificationCenter()
    let time = ManualAgentNotificationClock()
    let notifier = AgentStatusNotifier(center: center, clock: time.clock) { _ in
      .init(
        isFocused: model.isLeafActiveAndFocused(pane),
        settings: .init(),
        origin: "Window 1 · Tab 1",
        tabName: "Work",
        paneName: "Shell"
      )
    }
    model.agentStatusNotifier = notifier
    var reports = ProgramStatusRecords()
    reports.report(.init(state: state))
    model.updateProgramStatus(reports, for: pane)
    let target = AgentNotificationTarget(windowID: model.id, paneID: pane)
    #expect(center.posts.map(\.identifier) == [target.notificationID])

    model.selectPane(pane)
    #expect(model.sidebarTab(for: pane).status == nil)
    #expect(center.removals == [target.notificationID])
    model.selectPane(otherPane)
    time.advance(by: .seconds(4))
    model.updateProgramStatus(reports, for: pane)
    reports.report(.init(state: state))
    model.updateProgramStatus(reports, for: pane)
    #expect(center.posts.count == 1)
  }

  @Test func finishedResendStaysDeduplicatedAfterAnInterveningBlockedSummary() throws {
    let model = WindowModel()
    let pane = try #require(model.selectedSessionID)
    let center = RecordingNotificationCenter()
    let time = ManualAgentNotificationClock()
    let notifier = AgentStatusNotifier(center: center, clock: time.clock) { _ in
      .init(isFocused: false, settings: .init(), origin: "Window 1 · Tab 1", tabName: "Work", paneName: "Shell")
    }
    model.agentStatusNotifier = notifier
    var reports = ProgramStatusRecords()
    let finished = ProgramStatusRecords.Record(state: .done)
    reports.report(finished)
    model.updateProgramStatus(reports, for: pane)
    model.acknowledgeProgramStatus(for: pane)

    time.advance(by: .seconds(4))
    reports.report(.init(id: "child", state: .blocked))
    model.updateProgramStatus(reports, for: pane)
    reports.report(finished)
    model.updateProgramStatus(reports, for: pane)

    time.advance(by: .seconds(4))
    reports.report(.init(id: "child", state: .idle))
    model.updateProgramStatus(reports, for: pane)
    #expect(model.sidebarTab(for: pane).status == finished)
    #expect(center.posts.map(\.content.title) == ["Shell: Finished", "Shell: Needs your input"])
    #expect(center.removals.count == 1)
  }

  @Test func acknowledgingFinishedRecordBelowBlockedSummaryKeepsBlockedNotification() throws {
    let model = WindowModel()
    let pane = try #require(model.selectedSessionID)
    let center = RecordingNotificationCenter()
    let notifier = AgentStatusNotifier(center: center) { _ in
      .init(isFocused: false, settings: .init(), origin: "Window 1 · Tab 1", tabName: "Work", paneName: "Shell")
    }
    model.agentStatusNotifier = notifier
    var reports = ProgramStatusRecords()
    reports.report(.init(state: .done))
    reports.report(.init(id: "child", state: .blocked))
    model.updateProgramStatus(reports, for: pane)
    model.acknowledgeProgramStatus(for: pane)

    #expect(model.leafProgramStatuses[pane]?.root == nil)
    #expect(model.sidebarTab(for: pane).status?.state == .blocked)
    #expect(center.posts.map(\.content.title) == ["Shell: Needs your input"])
    #expect(center.removals.isEmpty)
  }

  @Test func openingNotificationDuringLaunchSelectsItsWindowTabAndPane() async throws {
    let coordinator = AppCoordinator()
    let window = coordinator.createWindow()
    let firstTab = try #require(window.selectedSessionID)
    window.splitLeaf(firstTab, direction: GHOSTTY_SPLIT_DIRECTION_RIGHT)
    let split = window.focusedLeaf(for: firstTab)
    window.setFocusedLeaf(firstTab, for: firstTab)
    window.addSession()
    let otherWindow = coordinator.createWindow()
    let otherTab = try #require(otherWindow.selectedSessionID)
    let target = AgentNotificationTarget(windowID: window.id, paneID: split)
    var activations = 0
    var shown: [UUID] = []
    var focused: ModHost.Pane?
    window.modHost.restoreTerminalFocus = { focused = $0 }
    let delegate = AppDelegate(agentNotificationCenter: RecordingNotificationCenter())
    let content = UNMutableNotificationContent()
    content.userInfo = target.userInfo
    let request = UNNotificationRequest(identifier: target.notificationID, content: content, trigger: nil)

    await delegate.didReceive(actionIdentifier: UNNotificationDefaultActionIdentifier, request: request)
    #expect(activations == 0)
    #expect(focused == nil)
    delegate.openAgentNotification = { target in
      coordinator.openAgentNotification(target, activate: { activations += 1 })
    }
    coordinator.terminalWindowDidAttach(id: otherWindow.id) { shown.append(otherWindow.id) }
    #expect(shown.isEmpty)
    coordinator.terminalWindowDidAttach(id: window.id) { shown.append(window.id) }
    coordinator.terminalWindowDidAttach(id: window.id) { shown.append(window.id) }

    #expect(activations == 1)
    #expect(shown == [window.id])
    #expect(window.selectedSessionID == firstTab)
    #expect(window.focusedLeaf(for: firstTab) == split)
    #expect(focused == .init(tab: firstTab, leaf: split))
    #expect(otherWindow.selectedSessionID == otherTab)
  }

  @Test func notificationForRemovedPaneOnlyActivatesApp() throws {
    let coordinator = AppCoordinator()
    let window = coordinator.createWindow()
    let tab = try #require(window.selectedSessionID)
    window.splitLeaf(tab, direction: GHOSTTY_SPLIT_DIRECTION_RIGHT)
    window.closeSplitLeaf(tab)
    let focused = window.focusedLeaf(for: tab)
    // The tab still has this UUID, but the pane with that UUID was closed.
    let target = AgentNotificationTarget(windowID: window.id, paneID: tab)
    let decoded = try #require(AgentNotificationTarget(userInfo: target.userInfo))
    var activated = false
    coordinator.openAgentNotification(decoded, activate: { activated = true }, showWindow: { _ in
      Issue.record("A missing pane must not bring a window forward")
    })
    #expect(activated)
    #expect(window.selectedSessionID == tab)
    #expect(window.focusedLeaf(for: tab) == focused)
  }
}

final class RecordingNotificationCenter: AgentNotificationCenter {
  var posts: [UNNotificationRequest] = []
  var removals: [String] = []
  var existingIDs: [String] = []
  var inventoryReads = 0

  func postAgentNotification(_ request: UNNotificationRequest) {
    posts.append(request)
  }

  func notificationIDs() async -> [String] {
    inventoryReads += 1
    return existingIDs
  }

  func removeAgentNotifications(_ identifiers: [String]) {
    removals.append(contentsOf: identifiers)
    existingIDs.removeAll { identifiers.contains($0) }
  }
}

final class ManualAgentNotificationClock {
  private(set) var now = ContinuousClock().now
  private var timers: [UUID: (deadline: ContinuousClock.Instant, fire: @MainActor () -> Void)] = [:]

  var clock: AgentNotificationClock {
    .init(now: { self.now }, schedule: { deadline, fire in
      let id = UUID()
      self.timers[id] = (deadline, fire)
      return { self.timers.removeValue(forKey: id) }
    })
  }

  func advance(by duration: Duration) {
    now += duration
    for (id, timer) in timers.sorted(by: { $0.value.deadline < $1.value.deadline }) where timer.deadline <= now {
      timers.removeValue(forKey: id)?.fire()
    }
  }
}
