import TerminalSession
import Testing

struct AgentNotificationPolicyTests {
  private typealias Record = ProgramStatusRecords.Record
  private let start = ContinuousClock().now
  private let context = AgentNotificationPolicy.Context(
    isFocused: false, settings: .init(), origin: "Window 1 · Tab 1", tabName: "Work", paneName: "Shell"
  )

  @Test(arguments: [
    (
      ProgramStatusRecords.Record(state: .blocked, kind: .permission, app: "agent", title: "Agent"),
      "agent: Needs approval"
    ),
    (.init(state: .blocked, kind: .question, title: "Agent"), "Agent: Has a question"),
    (.init(state: .blocked, kind: .auth), "Shell: Needs sign-in"),
    (.init(state: .blocked), "Shell: Needs your input"),
    (.init(state: .error, title: "Build", message: "Compile error"), "Build: Failed"),
    (.init(state: .done, title: "Build"), "Build: Finished")
  ])
  func formatsEligibleStates(_ record: ProgramStatusRecords.Record, _ expectedTitle: String) throws {
    var policy = AgentNotificationPolicy()
    let effect = policy.update(visible: record, context: context, now: start)
    guard case let .post(content) = try #require(effect) else {
      Issue.record("Expected to post the first notification")
      return
    }
    #expect(content.title == expectedTitle)
    #expect(content.body == record.message ?? "")
    #expect(content.subtitle == "Window 1 · Tab 1 · Work — Shell")
    #expect(content.playSound)
    #expect(policy.deadline == nil)
  }

  @Test(arguments: [ProgramStatusRecords.Record.State.idle, .working])
  func ignoresOngoingStates(_ state: ProgramStatusRecords.Record.State) {
    var policy = AgentNotificationPolicy()
    let record = Record(state: state)
    #expect(policy.update(visible: record, context: context, now: start) == nil)
    #expect(policy.deadline == nil)
  }

  @Test func ignoresSameIDAndContentButRecognizesEitherChanging() {
    var policy = AgentNotificationPolicy()
    let first = Record(id: "a", state: .blocked, message: "Continue?")
    let repeated = Record(id: "a", state: .blocked, message: "Continue?")
    let newID = Record(id: "b", state: .blocked, message: "Continue?")
    let newMessage = Record(id: "b", state: .blocked, message: "Review?")
    #expect(policy.update(visible: first, context: context, now: start)
      == .post(.init(record: first, context: context)))
    #expect(policy.update(visible: repeated, context: context, now: start + .seconds(3)) == nil)
    #expect(policy.update(visible: newID, context: context, now: start + .seconds(3))
      == .replace(.init(record: newID, context: context)))
    #expect(policy.update(visible: newMessage, context: context, now: start + .seconds(6))
      == .replace(.init(record: newMessage, context: context)))
  }

  @Test func postsOnlyTheLatestPendingStateAtTheDeadline() {
    var policy = AgentNotificationPolicy()
    var otherPane = AgentNotificationPolicy()
    let blocked = Record(state: .blocked)
    let error = Record(state: .error)
    let done = Record(state: .done)
    _ = policy.update(visible: blocked, context: context, now: start)
    #expect(policy.update(visible: error, context: context, now: start + .seconds(1)) == nil)
    #expect(otherPane.update(visible: error, context: context, now: start + .seconds(1))
      == .post(.init(record: error, context: context)))
    #expect(policy.update(visible: done, context: context, now: start + .seconds(2)) == nil)
    #expect(policy.deadline == start + .seconds(3))
    #expect(policy.deliverIfDue(context: context, now: start + .milliseconds(2999)) == nil)
    var currentContext = context
    currentContext.settings.playSound = false
    currentContext.tabName = "Renamed tab"
    #expect(policy.deliverIfDue(context: currentContext, now: start + .seconds(3))
      == .replace(.init(record: done, context: currentContext)))
    #expect(policy.deadline == nil)
    #expect(policy.deliverIfDue(context: context, now: start + .seconds(10)) == nil)
  }

  @Test(arguments: [nil, ProgramStatusRecords.Record(state: .working), .init(state: .idle)])
  func aQuietFinalStateCancelsDelivery(_ quiet: ProgramStatusRecords.Record?) {
    var policy = AgentNotificationPolicy()
    let blocked = Record(state: .blocked)
    let done = Record(state: .done)
    _ = policy.update(visible: blocked, context: context, now: start)
    _ = policy.update(visible: done, context: context, now: start + .seconds(1))
    _ = policy.update(visible: quiet, context: context, now: start + .seconds(2))
    #expect(policy.deadline == nil)
    #expect(policy.deliverIfDue(context: context, now: start + .seconds(3)) == nil)
  }

  @Test(arguments: [
    (ProgramStatusRecords.Record.State.blocked, AgentNotificationSettings(blocked: false)),
    (.error, .init(error: false)),
    (.done, .init(done: false))
  ])
  func honorsFocusAndSettings(
    _ state: ProgramStatusRecords.Record.State,
    _ stateDisabledSettings: AgentNotificationSettings
  ) {
    let record = Record(state: state)
    let blocked = Record(id: "first", state: .blocked)
    var restrictedContext = context
    restrictedContext.isFocused = true
    var focused = AgentNotificationPolicy()
    #expect(focused.update(visible: record, context: restrictedContext, now: start) == nil)
    #expect(focused.update(visible: record, context: context, now: start + .seconds(3)) == nil)

    restrictedContext.isFocused = false
    restrictedContext.settings.enabled = false
    var disabled = AgentNotificationPolicy()
    #expect(disabled.update(visible: record, context: restrictedContext, now: start) == nil)

    restrictedContext.settings = stateDisabledSettings
    var stateDisabled = AgentNotificationPolicy()
    #expect(stateDisabled.update(visible: record, context: restrictedContext, now: start) == nil)
    for updatedContext in [
      restrictedContext,
      .init(isFocused: true, settings: .init(), origin: "Window 1 · Tab 1", tabName: "Work", paneName: "Shell"),
      .init(
        isFocused: false,
        settings: .init(enabled: false),
        origin: "Window 1 · Tab 1",
        tabName: "Work",
        paneName: "Shell"
      )
    ] {
      var pending = AgentNotificationPolicy()
      _ = pending.update(visible: blocked, context: context, now: start)
      _ = pending.update(visible: record, context: context, now: start + .seconds(1))
      #expect(pending.deliverIfDue(context: updatedContext, now: start + .seconds(3)) == nil)
      #expect(pending.deadline == nil)
    }
  }

  @Test(arguments: [ProgramStatusRecords.Record.State.done, .error])
  func acknowledgesOnlyDeliveredFinishedStateAndSuppressesResends(_ state: ProgramStatusRecords.Record.State) {
    var policy = AgentNotificationPolicy()
    let blocked = Record(id: "child", state: .blocked)
    let finished = Record(state: state)
    _ = policy.update(visible: finished, context: context, now: start)
    #expect(policy.acknowledgeFinished(visible: nil) == .remove)
    #expect(policy.deadline == nil)

    #expect(policy.update(visible: blocked, context: context, now: start + .seconds(4))
      == .post(.init(record: blocked, context: context)))
    #expect(policy.acknowledgeFinished(visible: blocked) == nil)
    #expect(policy.update(visible: finished, context: context, now: start + .seconds(8)) == nil)
    #expect(policy.deadline == nil)
  }

  @Test func acknowledgingPendingFinishedPreservesDeliveredBlocked() {
    var policy = AgentNotificationPolicy()
    let blocked = Record(state: .blocked)
    let done = Record(state: .done)
    _ = policy.update(visible: blocked, context: context, now: start)
    _ = policy.update(visible: done, context: context, now: start + .seconds(1))
    #expect(policy.acknowledgeFinished(visible: nil) == nil)
    #expect(policy.deadline == nil)
  }

  @Test(
    arguments: [ProgramStatusRecords.Record.State.done, .error],
    [nil, ProgramStatusRecords.Record(state: .working), .init(state: .idle)]
  )
  func quietStateRemovesDeliveredFinished(
    _ state: ProgramStatusRecords.Record.State,
    _ quiet: ProgramStatusRecords.Record?
  ) {
    var policy = AgentNotificationPolicy()
    _ = policy.update(visible: Record(state: state), context: context, now: start)
    #expect(policy.update(visible: quiet, context: context, now: start + .seconds(1)) == .remove)
    #expect(policy.deadline == nil)
  }

  @Test func sanitizesOriginLabelsAndAppNameWithDisplayTextRules() {
    var context = context
    context.paneName = "Sh\u{200B}ell\u{2069}"
    context.tabName = "\u{202E}Work\u{2060}"
    let record = Record(state: .done, app: "ag\u{200E}ent\u{FEFF}", title: "Alternate")
    let content = AgentNotificationPolicy.Content(record: record, context: context)
    #expect(content.title == "agent: Finished")
    #expect(content.subtitle == "Window 1 · Tab 1 · Work — Shell")

    let fallback = Record(state: .error, app: "\u{061C}\u{200B}", title: "Alternate")
    #expect(AgentNotificationPolicy.Content(record: fallback, context: context).title == "Alternate: Failed")
  }

  @Test func closingRemovesTheNotificationAndPendingDelivery() {
    var policy = AgentNotificationPolicy()
    let blocked = Record(state: .blocked)
    let done = Record(state: .done)
    _ = policy.update(visible: blocked, context: context, now: start)
    _ = policy.update(visible: done, context: context, now: start + .seconds(1))
    #expect(policy.close() == .remove)
    #expect(policy.deadline == nil)
    #expect(policy.deliverIfDue(context: context, now: start + .seconds(3)) == nil)
  }
}
