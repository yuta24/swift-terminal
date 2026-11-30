import Foundation
import Observation
import Terminal

/// アプリケーション全体の設定を表すモデル。
///
/// `~/.config/swiftterminal/config.json` に永続化され、
/// 他マシンへの設定移行が容易な JSON フォーマットを使用する。
@Observable
final class AppSettings {
  /// スキーマバージョン。将来的なマイグレーション用。
  var version: Int = 1
  /// フォントファミリー名。空文字列の場合は libghostty のデフォルトを使用。
  var fontFamily: String = ""
  /// フォントサイズ（ポイント）。`nil` の場合は libghostty のデフォルトを使用。
  var fontSize: Double?
  /// カラーテーマ名。空文字列の場合は libghostty のデフォルトを使用。
  var theme: String = ""
  /// シェルコマンドパス。`nil` の場合はデフォルトシェルを使用。
  var command: String?
  /// アプリ起動時にウィンドウ・タブ・ペインのレイアウトを復元するかどうか。
  var restoreSession: Bool = false
  /// コマンド完了通知の閾値（秒）。`nil` の場合は通知無効。
  var notifyAfterSeconds: Double?
  var agentNotifications = AgentNotificationSettings()
  /// スクロールバーを表示するかどうか。
  var showScrollbar: Bool = true
  var loadMods = true
  @ObservationIgnored let modExecGate = ModExecApprovalGate()
  var modExecApprovals: [String: [String]] = [:] {
    didSet { modExecGate.replace(with: modExecApprovals) }
  }

  var modExecNotices: [String: [String]] = [:]

  private var applyTask: Task<Void, Never>?
  private var saveOnlyTask: Task<Void, Never>?

  init() {}

  /// ディスクから設定を読み込み、存在しない場合はデフォルト設定を返す。
  static func load() -> AppSettings {
    guard let snapshot = SettingsStore.load() else { return AppSettings() }
    return AppSettings(from: snapshot)
  }

  init(from snapshot: SettingsSnapshot) {
    version = snapshot.version
    fontFamily = snapshot.fontFamily ?? ""
    fontSize = snapshot.fontSize
    theme = snapshot.theme ?? ""
    command = snapshot.command
    restoreSession = snapshot.restoreSession ?? false
    notifyAfterSeconds = snapshot.notifyAfterSeconds
    agentNotifications = AgentNotificationSettings(
      enabled: snapshot.notifyAgentStatus ?? true,
      blocked: snapshot.notifyAgentBlocked ?? true,
      error: snapshot.notifyAgentError ?? true,
      done: snapshot.notifyAgentDone ?? true,
      playSound: snapshot.notifyAgentSound ?? true
    )
    showScrollbar = snapshot.showScrollbar ?? true
    loadMods = snapshot.loadMods ?? true
    modExecApprovals = snapshot.modExecApprovals ?? [:]
    modExecNotices = snapshot.modExecNotices ?? [:]
    modExecGate.replace(with: modExecApprovals)
  }

  func snapshot() -> SettingsSnapshot {
    SettingsSnapshot(
      fontFamily: fontFamily.isEmpty ? nil : fontFamily,
      fontSize: fontSize,
      theme: theme.isEmpty ? nil : theme,
      command: command,
      restoreSession: restoreSession ? true : nil,
      notifyAfterSeconds: notifyAfterSeconds,
      notifyAgentStatus: agentNotifications.enabled ? nil : false,
      notifyAgentBlocked: agentNotifications.blocked ? nil : false,
      notifyAgentError: agentNotifications.error ? nil : false,
      notifyAgentDone: agentNotifications.done ? nil : false,
      notifyAgentSound: agentNotifications.playSound ? nil : false,
      showScrollbar: showScrollbar ? nil : false,
      loadMods: loadMods ? nil : false,
      modExecApprovals: modExecApprovals.isEmpty ? nil : modExecApprovals,
      modExecNotices: modExecNotices.isEmpty ? nil : modExecNotices
    )
  }

  /// Appearance 設定がデフォルトから変更されているかどうか。
  var hasCustomAppearance: Bool {
    let snap = snapshot()
    return snap.fontFamily != nil || snap.fontSize != nil || snap.theme != nil
      || snap.showScrollbar != nil
  }

  /// Appearance 設定のみを初期状態に戻す。
  func resetAppearance() {
    fontFamily = ""
    fontSize = nil
    theme = ""
    showScrollbar = true
    saveAndApply()
  }

  /// 設定を JSON ファイルに保存し、libghostty に即時反映する。
  func saveAndApply() {
    applyTask?.cancel()
    applyTask = Task {
      try? await Task.sleep(for: .milliseconds(200))
      guard !Task.isCancelled else { return }
      SettingsStore.save(snapshot())
      applyToGhostty()
    }
  }

  /// 設定を JSON ファイルに保存する（libghostty への反映なし）。
  ///
  /// ターミナル描画に影響しないアプリ動作設定の変更に使用する。
  func saveOnly() {
    saveOnlyTask?.cancel()
    saveOnlyTask = Task {
      try? await Task.sleep(for: .milliseconds(200))
      guard !Task.isCancelled else { return }
      SettingsStore.save(snapshot())
    }
  }

  /// デバウンス中の保存を即座にフラッシュする。アプリ終了時に呼び出す。
  func flushPendingSave() {
    let hasPending = applyTask != nil || saveOnlyTask != nil
    applyTask?.cancel()
    applyTask = nil
    saveOnlyTask?.cancel()
    saveOnlyTask = nil
    guard hasPending else { return }
    SettingsStore.save(snapshot())
  }

  /// Ghostty 形式の一時ファイルを生成し、Terminal の設定ファサードで適用する。
  func applyToGhostty() {
    let lines = ghosttyConfigLines()
    guard !lines.isEmpty else {
      GhosttyApp.shared.reloadConfig(from: "/dev/null")
      return
    }

    let tempDir = FileManager.default.temporaryDirectory
    let tempFile = tempDir.appendingPathComponent("swiftterminal-config")
    do {
      try lines.joined(separator: "\n").write(to: tempFile, atomically: true, encoding: .utf8)
      GhosttyApp.shared.reloadConfig(from: tempFile.path)
      try? FileManager.default.removeItem(at: tempFile)
    } catch {
      print("[AppSettings] failed to write temp config: \(error)")
    }
  }

  private func ghosttyConfigLines() -> [String] {
    var lines = ["desktop-notifications = true"]
    if !fontFamily.isEmpty {
      // font-family は RepeatableString のため、空文字列でリセットしてから設定する
      lines.append("font-family = ")
      lines.append("font-family = \(fontFamily)")
    }
    if let fontSize, fontSize > 0 {
      lines.append("font-size = \(fontSize)")
    }
    if !theme.isEmpty {
      lines.append("theme = \(theme)")
    }
    if let command, !command.isEmpty {
      lines.append("command = \(command)")
    }
    return lines
  }
}

/// JSON シリアライズ用の `Codable` 構造体。
///
/// 未設定の項目は JSON から省略される。
struct SettingsSnapshot: Codable {
  var version: Int = 1
  var fontFamily: String?
  var fontSize: Double?
  var theme: String?
  var command: String?
  var restoreSession: Bool?
  var notifyAfterSeconds: Double?
  var notifyAgentStatus: Bool?
  var notifyAgentBlocked: Bool?
  var notifyAgentError: Bool?
  var notifyAgentDone: Bool?
  var notifyAgentSound: Bool?
  var showScrollbar: Bool?
  var loadMods: Bool?
  var modExecApprovals: [String: [String]]?
  var modExecNotices: [String: [String]]?

  enum CodingKeys: String, CodingKey {
    case version
    case fontFamily = "font-family"
    case fontSize = "font-size"
    case theme
    case command
    case restoreSession = "restore-session"
    case notifyAfterSeconds = "notify-after-seconds"
    case notifyAgentStatus = "notify-agent-status"
    case notifyAgentBlocked = "notify-agent-blocked"
    case notifyAgentError = "notify-agent-error"
    case notifyAgentDone = "notify-agent-done"
    case notifyAgentSound = "notify-agent-sound"
    case showScrollbar = "show-scrollbar"
    case loadMods = "load-mods"
    case modExecApprovals = "mod-exec-approvals"
    case modExecNotices = "mod-exec-notices"
  }
}
