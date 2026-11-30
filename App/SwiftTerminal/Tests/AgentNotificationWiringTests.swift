import Foundation
import TerminalSession
import Testing
import UserNotifications

struct AgentNotificationWiringTests {
  @Test(arguments: [
    (true, true, true),
    (false, true, true),
    (true, false, true),
    (true, true, false)
  ])
  func onlySuppressesWhenApplicationWindowAndPaneAreFocused(
    _ appIsActive: Bool,
    _ targetWindowIsKey: Bool,
    _ paneIsFocused: Bool
  ) throws {
    let center = RecordingNotificationCenter()
    let coordinator = AppCoordinator()
    let terminalWindowID = UUID()
    let otherWindowID = UUID()
    let keyWindowID = targetWindowIsKey ? terminalWindowID : otherWindowID
    coordinator.configureAgentNotifications(
      settings: AppSettings(), center: center, isAppActive: { appIsActive },
      isKeyWindow: { $0 == keyWindowID }
    )
    _ = coordinator.createWindow(id: otherWindowID)
    let window = coordinator.createWindow(id: terminalWindowID)
    window.addSession()
    let pane = try #require(window.selectedSessionID)
    window.updateTitle("Fa\u{202E}ke\u{200B} name", for: pane)
    if !paneIsFocused { window.selectPrevious() }

    var reports = ProgramStatusRecords()
    reports.report(.init(state: .blocked, app: "ag\u{2067}ent\u{FEFF}"))
    window.updateProgramStatus(reports, for: pane)

    if appIsActive, targetWindowIsKey, paneIsFocused {
      #expect(center.posts.isEmpty)
    } else {
      let request = try #require(center.posts.first)
      #expect(request.content.title == "agent: Needs your input")
      #expect(request.content.subtitle == "Window 2 · Tab 2 · Fake name — Fake name")
    }
  }

  @Test func timerUsesLatestStateAndSettingsAtOriginalDeadline() throws {
    let center = RecordingNotificationCenter()
    let time = ManualAgentNotificationClock()
    let settings = AppSettings()
    let coordinator = AppCoordinator()
    coordinator.configureAgentNotifications(
      settings: settings,
      center: center,
      clock: time.clock,
      isAppActive: { false }
    )
    let window = coordinator.createWindow()
    let pane = try #require(window.selectedSessionID)
    var reports = ProgramStatusRecords()
    reports.report(.init(state: .blocked, kind: .permission))
    window.updateProgramStatus(reports, for: pane)
    time.advance(by: .seconds(1))
    reports.report(.init(state: .error))
    window.updateProgramStatus(reports, for: pane)
    time.advance(by: .seconds(1))
    reports.report(.init(state: .done, message: "Complete"))
    window.updateProgramStatus(reports, for: pane)
    settings.agentNotifications.playSound = false
    time.advance(by: .milliseconds(999))
    #expect(center.posts.count == 1)

    time.advance(by: .milliseconds(1))
    #expect(center.posts.map(\.content.title) == ["Pane: Needs approval", "Pane: Finished"])
    #expect(center.posts.last?.content.body == "Complete")
    #expect(center.posts.last?.content.sound == nil)
    #expect(Set(center.posts.map(\.identifier)).count == 1)
    time.advance(by: .seconds(10))
    #expect(center.posts.count == 2)
  }

  @Test func movingTabCarriesPendingNotificationToDestination() throws {
    let center = RecordingNotificationCenter()
    let time = ManualAgentNotificationClock()
    let coordinator = AppCoordinator()
    coordinator.configureAgentNotifications(
      settings: AppSettings(), center: center, clock: time.clock, isAppActive: { false }
    )
    let source = coordinator.createWindow()
    let destination = coordinator.createWindow()
    let pane = try #require(source.selectedSessionID)
    let previousTarget = AgentNotificationTarget(windowID: source.id, paneID: pane)
    let newTarget = AgentNotificationTarget(windowID: destination.id, paneID: pane)
    var reports = ProgramStatusRecords()
    reports.report(.init(state: .blocked))
    source.updateProgramStatus(reports, for: pane)
    time.advance(by: .seconds(1))
    reports.report(.init(state: .done))
    source.updateProgramStatus(reports, for: pane)
    time.advance(by: .seconds(1))

    coordinator.transferSession(pane, from: source.id, to: destination.id, at: 1)
    #expect(center.removals == [previousTarget.notificationID])
    time.advance(by: .milliseconds(999))
    #expect(center.posts.map(\.identifier) == [previousTarget.notificationID])
    time.advance(by: .milliseconds(1))

    #expect(center.posts.map(\.identifier) == [previousTarget.notificationID, newTarget.notificationID])
    #expect(center.removals == [previousTarget.notificationID])
    let moved = try #require(center.posts.last)
    #expect(AgentNotificationTarget(userInfo: moved.content.userInfo) == newTarget)
    #expect(moved.content.title == "Pane: Finished")
    #expect(moved.content.subtitle.hasPrefix("Window 2 · Tab 2 · "))
    time.advance(by: .seconds(4))
    reports.report(.init(state: .done))
    destination.updateProgramStatus(reports, for: pane)
    #expect(center.posts.count == 2)
  }

  @Test func cleanupRemovesOnlyAgentNotificationsAtLaunchAndTermination() async {
    let center = RecordingNotificationCenter()
    center.existingIDs = ["agent-status.old", "agent-status.old", "command-id", "osc-id"]
    let delegate = AppDelegate(agentNotificationCenter: center)
    await delegate.prepareAgentNotifications()
    await delegate.prepareAgentNotifications()
    #expect(center.removals == ["agent-status.old"])
    #expect(center.existingIDs == ["command-id", "osc-id"])
    #expect(center.inventoryReads == 1)

    center.existingIDs += ["agent-status.new", "another-command"]
    await delegate.clearAgentNotificationsAtTermination()
    #expect(center.removals == ["agent-status.old", "agent-status.new"])
    #expect(center.existingIDs == ["command-id", "osc-id", "another-command"])
  }

  @Test func delegateAcceptsOnlyMatchingDefaultAgentActions() async {
    let delegate = AppDelegate(agentNotificationCenter: RecordingNotificationCenter())
    let target = AgentNotificationTarget(windowID: UUID(), paneID: UUID())
    let content = UNMutableNotificationContent()
    content.userInfo = target.userInfo
    let request = UNNotificationRequest(identifier: target.notificationID, content: content, trigger: nil)
    let unrelatedRequest = UNNotificationRequest(identifier: "unrelated", content: content, trigger: nil)
    var opened: [AgentNotificationTarget] = []
    delegate.openAgentNotification = { opened.append($0) }
    await delegate.didReceive(actionIdentifier: UNNotificationDismissActionIdentifier, request: request)
    await delegate.didReceive(actionIdentifier: UNNotificationDefaultActionIdentifier, request: unrelatedRequest)
    #expect(opened.isEmpty)
    await delegate.didReceive(actionIdentifier: UNNotificationDefaultActionIdentifier, request: request)
    #expect(opened == [target])
  }
}
