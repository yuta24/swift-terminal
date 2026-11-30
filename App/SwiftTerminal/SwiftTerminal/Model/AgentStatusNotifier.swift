import Foundation
import UserNotifications

nonisolated struct AgentNotificationTarget: Hashable {
  static let notificationPrefix = "agent-status."
  let windowID: UUID
  let paneID: UUID

  init(windowID: UUID, paneID: UUID) {
    self.windowID = windowID
    self.paneID = paneID
  }

  init?(userInfo: [AnyHashable: Any]) {
    guard let windowID = (userInfo["windowID"] as? String).flatMap(UUID.init(uuidString:)),
          let paneID = (userInfo["paneID"] as? String).flatMap(UUID.init(uuidString:)) else { return nil }
    self.init(windowID: windowID, paneID: paneID)
  }

  var userInfo: [AnyHashable: Any] {
    ["windowID": windowID.uuidString, "paneID": paneID.uuidString]
  }

  var notificationID: String {
    "\(Self.notificationPrefix)\(windowID.uuidString).\(paneID.uuidString)"
  }
}

protocol AgentNotificationCenter {
  func postAgentNotification(_ request: UNNotificationRequest)
  func notificationIDs() async -> [String]
  func removeAgentNotifications(_ identifiers: [String])
}

extension AgentNotificationCenter {
  func clearAgentNotifications() async {
    let identifiers = await Set(notificationIDs()).filter {
      $0.hasPrefix(AgentNotificationTarget.notificationPrefix)
    }
    guard !identifiers.isEmpty else { return }
    removeAgentNotifications(identifiers.sorted())
  }
}

extension UNUserNotificationCenter: AgentNotificationCenter {
  func postAgentNotification(_ request: UNNotificationRequest) {
    add(request)
  }

  func notificationIDs() async -> [String] {
    let pending = await pendingNotificationRequests()
    let delivered = await deliveredNotifications()
    return pending.map(\.identifier) + delivered.map(\.request.identifier)
  }

  func removeAgentNotifications(_ identifiers: [String]) {
    removePendingNotificationRequests(withIdentifiers: identifiers)
    removeDeliveredNotifications(withIdentifiers: identifiers)
  }
}

struct AgentNotificationClock {
  let now: () -> ContinuousClock.Instant
  let schedule: @MainActor (ContinuousClock.Instant, @escaping @MainActor () -> Void) -> (() -> Void)

  static let continuous = Self(now: { ContinuousClock().now }, schedule: scheduleContinuous)

  private static func scheduleContinuous(
    _ deadline: ContinuousClock.Instant,
    _ fire: @escaping @MainActor () -> Void
  ) -> () -> Void {
    let timer = Task {
      do { try await ContinuousClock().sleep(until: deadline) } catch { return }
      guard !Task.isCancelled else { return }
      fire()
    }
    return { timer.cancel() }
  }
}

final class AgentStatusNotifier {
  private let center: any AgentNotificationCenter
  private let contextFor: (AgentNotificationTarget) -> AgentNotificationPolicy.Context?
  private let clock: AgentNotificationClock
  private var policies: [AgentNotificationTarget: AgentNotificationPolicy] = [:]
  private var cancelTimers: [AgentNotificationTarget: () -> Void] = [:]
  private var isStopped = false

  init(
    center: any AgentNotificationCenter = UNUserNotificationCenter.current(),
    clock: AgentNotificationClock = .continuous,
    context: @escaping (AgentNotificationTarget) -> AgentNotificationPolicy.Context?
  ) {
    self.center = center
    self.clock = clock
    contextFor = context
  }

  func update(_ target: AgentNotificationTarget, visible: AgentNotificationPolicy.Record?) {
    guard !isStopped, let context = contextFor(target) else { return }
    changePolicy(for: target) {
      $0.update(visible: visible, context: context, now: clock.now())
    }
  }

  func acknowledgeFinished(_ target: AgentNotificationTarget, visible: AgentNotificationPolicy.Record?) {
    guard !isStopped else { return }
    changePolicy(for: target) { $0.acknowledgeFinished(visible: visible) }
  }

  func close(_ target: AgentNotificationTarget) {
    guard !isStopped else { return }
    cancelTimers.removeValue(forKey: target)?()
    var policy = policies.removeValue(forKey: target) ?? AgentNotificationPolicy()
    apply(policy.close(), to: target)
  }

  func transfer(_ source: AgentNotificationTarget, to destination: AgentNotificationTarget) {
    guard !isStopped, source != destination else { return }
    cancelTimers.removeValue(forKey: source)?()
    apply(.remove, to: source)
    guard var policy = policies.removeValue(forKey: source) else { return }
    policy.forgetDeliveredNotification()
    policies[destination] = policy
    rescheduleTimer(for: destination)
  }

  func stop() {
    guard !isStopped else { return }
    isStopped = true
    for cancel in cancelTimers.values {
      cancel()
    }
    cancelTimers.removeAll()
    if !policies.isEmpty {
      center.removeAgentNotifications(policies.keys.map(\.notificationID))
    }
    policies.removeAll()
  }

  private func changePolicy(
    for target: AgentNotificationTarget,
    _ change: (inout AgentNotificationPolicy) -> AgentNotificationPolicy.Effect?
  ) {
    let previousDeadline = policies[target]?.deadline
    if let effect = change(&policies[target, default: AgentNotificationPolicy()]) {
      apply(effect, to: target)
    }
    if policies[target]?.deadline != previousDeadline { rescheduleTimer(for: target) }
  }

  private func rescheduleTimer(for target: AgentNotificationTarget) {
    cancelTimers.removeValue(forKey: target)?()
    guard let deadline = policies[target]?.deadline else { return }
    cancelTimers[target] = clock.schedule(deadline) { [weak self] in
      self?.deliverIfDue(target)
    }
  }

  private func deliverIfDue(_ target: AgentNotificationTarget) {
    guard !isStopped else { return }
    cancelTimers.removeValue(forKey: target)
    guard let context = contextFor(target) else {
      close(target)
      return
    }
    changePolicy(for: target) { $0.deliverIfDue(context: context, now: clock.now()) }
  }

  private func apply(_ effect: AgentNotificationPolicy.Effect, to target: AgentNotificationTarget) {
    switch effect {
    case let .post(notification), let .replace(notification):
      let content = UNMutableNotificationContent()
      content.title = notification.title
      content.body = notification.body
      content.subtitle = notification.subtitle
      content.sound = notification.playSound ? .default : nil
      content.userInfo = target.userInfo
      // UserNotifications replaces an existing notification with the same identifier.
      center.postAgentNotification(UNNotificationRequest(
        identifier: target.notificationID, content: content, trigger: nil
      ))
    case .remove:
      center.removeAgentNotifications([target.notificationID])
    }
  }
}
