import TerminalSession

struct AgentNotificationSettings: Equatable {
  var enabled = true
  var blocked = true
  var error = true
  var done = true
  var playSound = true
}

nonisolated struct AgentNotificationPolicy {
  typealias Record = ProgramStatusRecords.Record

  struct Context {
    var isFocused: Bool
    var settings: AgentNotificationSettings
    var origin: String
    var tabName: String
    var paneName: String

    func allows(_ state: Record.State) -> Bool {
      guard settings.enabled, !isFocused else { return false }
      return switch state {
      case .blocked: settings.blocked
      case .error: settings.error
      case .done: settings.done
      case .working, .idle: false
      }
    }
  }

  struct Content: Equatable {
    let title: String
    let body: String
    let subtitle: String
    let playSound: Bool

    init(record: Record, context: Context) {
      let paneName = Record.displayText(context.paneName) ?? "Pane"
      let tabName = Record.displayText(context.tabName) ?? "Tab"
      let name = Record.displayText(record.app) ?? record.title ?? paneName
      let status = switch (record.state, record.kind) {
      case (.blocked, .permission): "Needs approval"
      case (.blocked, .question): "Has a question"
      case (.blocked, .auth): "Needs sign-in"
      case (.blocked, nil): "Needs your input"
      case (.error, _): "Failed"
      case (.done, _): "Finished"
      case (.working, _), (.idle, _): ""
      }
      title = "\(name): \(status)"
      body = record.message ?? ""
      subtitle = "\(context.origin) · \(tabName) — \(paneName)"
      playSound = context.settings.playSound
    }
  }

  enum Effect: Equatable {
    case post(Content)
    case replace(Content)
    case remove
  }

  private var visibleStatus: Record?
  private var notifiedRecords: [String: Record] = [:]
  private var pending: Record?
  private var lastDelivery: ContinuousClock.Instant?
  private var deliveredState: Record.State?

  var deadline: ContinuousClock.Instant? {
    pending.flatMap { _ in lastDelivery?.advanced(by: .seconds(3)) }
  }

  mutating func update(
    visible: Record?,
    context: Context,
    now: ContinuousClock.Instant
  ) -> Effect? {
    guard visible != visibleStatus else { return nil }
    visibleStatus = visible
    pending = nil
    guard let visible, visible.state != .working, visible.state != .idle else {
      return removeFinishedNotification()
    }
    guard notifiedRecords[visible.id] != visible, context.allows(visible.state) else { return nil }
    pending = visible
    return deliverIfDue(context: context, now: now)
  }

  mutating func deliverIfDue(context: Context, now: ContinuousClock.Instant) -> Effect? {
    guard let pending else { return nil }
    if let deadline, now < deadline { return nil }
    self.pending = nil
    guard context.allows(pending.state) else { return nil }
    let content = Content(record: pending, context: context)
    let effect: Effect = deliveredState == nil ? .post(content) : .replace(content)
    lastDelivery = now
    deliveredState = pending.state
    notifiedRecords[pending.id] = pending
    return effect
  }

  mutating func acknowledgeFinished(visible: Record?) -> Effect? {
    visibleStatus = visible
    if pending != visible { pending = nil }
    return removeFinishedNotification()
  }

  mutating func forgetDeliveredNotification() {
    deliveredState = nil
  }

  private mutating func removeFinishedNotification() -> Effect? {
    guard deliveredState == .done || deliveredState == .error else { return nil }
    forgetDeliveredNotification()
    return .remove
  }

  mutating func close() -> Effect {
    self = Self()
    return .remove
  }
}
