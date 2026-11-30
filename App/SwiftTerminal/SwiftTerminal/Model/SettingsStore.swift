import Foundation

/// 設定の JSON ファイル永続化を管理する。
///
/// `~/.config/swiftterminal/config.json` に保存し、
/// dotfiles 管理ツールとの親和性を確保する。
enum SettingsStore {
  private static var directoryURL: URL {
    FileManager.default.homeDirectoryForCurrentUser
      .appendingPathComponent(".config/swiftterminal", isDirectory: true)
  }

  static var modsDirectoryURL: URL {
    directoryURL.appendingPathComponent("mods", isDirectory: true)
  }

  /// 設定を JSON ファイルに保存する。
  static func save(_ snapshot: SettingsSnapshot, in directory: URL = directoryURL) {
    do {
      try FileManager.default.createDirectory(
        at: directory, withIntermediateDirectories: true
      )
      let encoder = JSONEncoder()
      encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
      let data = try encoder.encode(snapshot)
      try data.write(to: directory.appendingPathComponent("config.json"), options: .atomic)
    } catch {
      print("[SettingsStore] save failed: \(error)")
    }
  }

  /// JSON ファイルから設定を読み込む。
  /// ファイルが存在しない場合やバージョン不一致の場合は `nil` を返す。
  static func load(from directory: URL = directoryURL) -> SettingsSnapshot? {
    let fileURL = directory.appendingPathComponent("config.json")
    guard FileManager.default.fileExists(atPath: fileURL.path) else { return nil }
    do {
      let data = try Data(contentsOf: fileURL)
      let snapshot = try JSONDecoder().decode(SettingsSnapshot.self, from: data)
      guard snapshot.version == 1 else {
        print("[SettingsStore] unsupported version: \(snapshot.version)")
        return nil
      }
      return snapshot
    } catch {
      print("[SettingsStore] load failed: \(error)")
      return nil
    }
  }
}
