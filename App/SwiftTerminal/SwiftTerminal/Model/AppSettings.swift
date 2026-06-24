import Foundation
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

  private var applyTask: Task<Void, Never>?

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
  }

  func snapshot() -> SettingsSnapshot {
    SettingsSnapshot(
      fontFamily: fontFamily.isEmpty ? nil : fontFamily,
      fontSize: fontSize,
      theme: theme.isEmpty ? nil : theme,
      command: command
    )
  }

  /// いずれかの設定がデフォルトから変更されているかどうか。
  ///
  /// `snapshot()` の正規化ルールに基づいて判定する。
  var hasCustomValues: Bool {
    let snap = snapshot()
    return snap.fontFamily != nil || snap.fontSize != nil
      || snap.theme != nil || snap.command != nil
  }

  /// 全設定を初期状態に戻す。
  func resetToDefaults() {
    fontFamily = ""
    fontSize = nil
    theme = ""
    command = nil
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

  /// デバウンス中の保存を即座にフラッシュする。アプリ終了時に呼び出す。
  func flushPendingSave() {
    guard applyTask != nil else { return }
    applyTask?.cancel()
    applyTask = nil
    SettingsStore.save(snapshot())
  }

  /// Ghostty 形式の一時ファイルを生成し、`ghostty_app_update_config` で適用する。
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
    var lines: [String] = []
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

  enum CodingKeys: String, CodingKey {
    case version
    case fontFamily = "font-family"
    case fontSize = "font-size"
    case theme
    case command
  }
}
