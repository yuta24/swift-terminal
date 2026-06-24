import AppKit
import UserNotifications

enum CommandNotifier {
  static func requestPermission() {
    UNUserNotificationCenter.current().requestAuthorization(options: [.alert, .sound]) { _, _ in }
  }

  static func notifyIfNeeded(
    exitCode: Int16,
    durationNanoseconds: UInt64,
    leafID: UUID,
    model: WindowModel?,
    threshold: Double?
  ) {
    guard let threshold, threshold.isFinite, threshold > 0, let model else { return }

    let durationSeconds = Double(durationNanoseconds) / 1_000_000_000
    guard durationSeconds >= threshold else { return }

    if NSApp.isActive,
       model.isLeafActiveAndFocused(leafID),
       NSApp.keyWindow != nil {
      return
    }

    let content = UNMutableNotificationContent()
    content.title = "Command Finished"
    let formatted = formatDuration(durationSeconds)
    if exitCode == 0 {
      content.body = "Completed in \(formatted)"
    } else {
      content.body = "Failed (exit \(exitCode)) after \(formatted)"
    }
    content.sound = .default

    let request = UNNotificationRequest(
      identifier: UUID().uuidString,
      content: content,
      trigger: nil
    )
    UNUserNotificationCenter.current().add(request)
  }

  static func sendDesktopNotification(title: String, body: String) {
    let content = UNMutableNotificationContent()
    content.title = title.isEmpty ? "SwiftTerminal" : title
    content.body = body
    content.sound = .default

    let request = UNNotificationRequest(
      identifier: UUID().uuidString,
      content: content,
      trigger: nil
    )
    UNUserNotificationCenter.current().add(request)
  }

  private static func formatDuration(_ seconds: Double) -> String {
    if seconds < 60 {
      return "\(Int(seconds))s"
    } else if seconds < 3600 {
      let m = Int(seconds) / 60
      let s = Int(seconds) % 60
      return s > 0 ? "\(m)m \(s)s" : "\(m)m"
    } else {
      let h = Int(seconds) / 3600
      let m = (Int(seconds) % 3600) / 60
      return m > 0 ? "\(h)h \(m)m" : "\(h)h"
    }
  }
}
