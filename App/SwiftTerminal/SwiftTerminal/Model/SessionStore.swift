import Foundation

/// セッション状態のディスク永続化を管理する。
enum SessionStore {
  private static let directoryURL: URL = FileManager.default
    .urls(for: .applicationSupportDirectory, in: .userDomainMask).first!
    .appendingPathComponent("SwiftTerminal", isDirectory: true)

  private static var fileURL: URL {
    directoryURL.appendingPathComponent("sessions.json")
  }

  /// スナップショットを JSON ファイルに保存する。
  static func save(_ snapshot: AppSnapshot) {
    do {
      try FileManager.default.createDirectory(
        at: directoryURL, withIntermediateDirectories: true
      )
      let encoder = JSONEncoder()
      encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
      let data = try encoder.encode(snapshot)
      try data.write(to: fileURL, options: .atomic)
    } catch {
      print("[SessionStore] save failed: \(error)")
    }
  }

  /// JSON ファイルからスナップショットを読み込む。
  /// サポート外のバージョンや破損データの場合は `nil` を返す。
  static func load() -> AppSnapshot? {
    guard FileManager.default.fileExists(atPath: fileURL.path) else { return nil }
    do {
      let data = try Data(contentsOf: fileURL)
      let snapshot = try JSONDecoder().decode(AppSnapshot.self, from: data)
      guard snapshot.version == 1 else {
        print("[SessionStore] unsupported version: \(snapshot.version)")
        return nil
      }
      return snapshot
    } catch {
      print("[SessionStore] load failed: \(error)")
      return nil
    }
  }

  /// 保存ファイルを削除する。
  static func clear() {
    try? FileManager.default.removeItem(at: fileURL)
  }
}
