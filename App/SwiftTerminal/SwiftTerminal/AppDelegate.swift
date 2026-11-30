import AppKit
import Mods
import UserNotifications

/// アプリケーション終了時にウィンドウ閉鎖前の状態を保存するデリゲート。
class AppDelegate: NSObject, NSApplicationDelegate, UNUserNotificationCenterDelegate {
  var onTerminate: (() -> Void)?
  var openAgentNotification: ((AgentNotificationTarget) -> Void)? {
    didSet {
      guard let openAgentNotification, let target = pendingAgentNotification else { return }
      pendingAgentNotification = nil
      openAgentNotification(target)
    }
  }

  private var pendingAgentNotification: AgentNotificationTarget?
  private lazy var agentNotificationCenter: any AgentNotificationCenter = UNUserNotificationCenter.current()
  private var startupCleanup: Task<Void, Never>?
  private(set) var isTerminating = false

  override init() {
    super.init()
  }

  init(agentNotificationCenter: any AgentNotificationCenter) {
    super.init()
    self.agentNotificationCenter = agentNotificationCenter
  }

  func applicationWillFinishLaunching(_ notification: Notification) {
    UNUserNotificationCenter.current().delegate = self
    _ = startAgentNotificationCleanup()
  }

  func prepareAgentNotifications() async {
    await startAgentNotificationCleanup().value
  }

  private func startAgentNotificationCleanup() -> Task<Void, Never> {
    if let startupCleanup { return startupCleanup }
    let task = Task { [agentNotificationCenter] in
      await agentNotificationCenter.clearAgentNotifications()
    }
    startupCleanup = task
    return task
  }

  func clearAgentNotificationsAtTermination() async {
    await startupCleanup?.value
    await agentNotificationCenter.clearAgentNotifications()
  }

  func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
    guard !isTerminating else { return .terminateLater }
    isTerminating = true
    onTerminate?()
    ModTermination.waitForCleanup(
      shutdown: {
        async let notifications: Void = self.clearAgentNotificationsAtTermination()
        await ModProcessRunner.shutdownAppProcesses()
        await notifications
      },
      reply: { sender.reply(toApplicationShouldTerminate: true) }
    )
    return .terminateLater
  }

  func userNotificationCenter(
    _ center: UNUserNotificationCenter,
    willPresent notification: UNNotification
  ) async -> UNNotificationPresentationOptions {
    [.banner, .sound]
  }

  nonisolated func userNotificationCenter(
    _ center: UNUserNotificationCenter,
    didReceive response: UNNotificationResponse
  ) async {
    await didReceive(actionIdentifier: response.actionIdentifier, request: response.notification.request)
  }

  nonisolated func didReceive(actionIdentifier: String, request: UNNotificationRequest) async {
    guard actionIdentifier == UNNotificationDefaultActionIdentifier else { return }
    guard let target = AgentNotificationTarget(userInfo: request.content.userInfo),
          request.identifier == target.notificationID else { return }
    await routeAgentNotification(target)
  }

  private func routeAgentNotification(_ target: AgentNotificationTarget) {
    if let openAgentNotification {
      openAgentNotification(target)
    } else {
      pendingAgentNotification = target
    }
  }
}
