import Foundation
import Testing

struct AgentNotificationSettingsTests {
  @Test func oldConfigUsesDefaultsAndKeepsCommandNotificationsIndependent() throws {
    let data = Data(#"{"version":1,"notify-after-seconds":30}"#.utf8)
    let snapshot = try JSONDecoder().decode(SettingsSnapshot.self, from: data)
    let settings = AppSettings(from: snapshot)
    #expect(settings.agentNotifications == AgentNotificationSettings())
    #expect(settings.notifyAfterSeconds == 30)
    let written = settings.snapshot()
    #expect(written.notifyAgentStatus == nil)
    #expect(written.notifyAgentBlocked == nil)
    #expect(written.notifyAgentError == nil)
    #expect(written.notifyAgentDone == nil)
    #expect(written.notifyAgentSound == nil)
  }

  @Test func savesAndReloadsAgentNotificationPreferences() throws {
    let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: directory) }
    let settings = AppSettings()
    settings.notifyAfterSeconds = 45
    settings.agentNotifications = .init(enabled: false, blocked: false, error: false, done: false, playSound: false)
    SettingsStore.save(settings.snapshot(), in: directory)

    let data = try Data(contentsOf: directory.appendingPathComponent("config.json"))
    let object = try #require(try JSONSerialization.jsonObject(with: data) as? [String: Any])
    for key in ["notify-agent-status", "notify-agent-blocked", "notify-agent-error", "notify-agent-done",
                "notify-agent-sound"] {
      #expect(object[key] as? Bool == false)
    }
    let decoded = try AppSettings(from: #require(SettingsStore.load(from: directory)))
    #expect(decoded.agentNotifications == settings.agentNotifications)
    #expect(decoded.notifyAfterSeconds == 45)
  }
}
