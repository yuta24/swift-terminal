import Foundation

/// 個々のターミナルタブを表すセッション。
///
/// 一意な識別子と表示タイトルを持つ。タイトルはシェルからの
/// タイトル変更エスケープシーケンスにより動的に更新される。
struct TerminalSession: Identifiable, Codable {
  /// セッションの一意な識別子。
  let id: UUID
  /// タブに表示されるタイトル。
  var title: String

  /// 新しいセッションを作成する。
  /// - Parameters:
  ///   - id: セッション ID。省略時は自動生成。
  ///   - title: 初期タイトル。
  init(id: UUID = UUID(), title: String) {
    self.id = id
    self.title = title
  }
}
