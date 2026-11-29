import Foundation
import Terminal
import TerminalSession

/// 個々のターミナルタブを表すセッション。
///
/// 一意な識別子と表示タイトルを持つ。タイトルはシェルからの
/// タイトル変更エスケープシーケンスにより動的に更新される。
struct TerminalSession: Identifiable, Codable {
  /// セッションの一意な識別子。
  let id: UUID
  /// タブに表示されるタイトル。
  var title: String
  /// Rex セッションを表示するタブの場合の接続先。ローカルシェルなら `nil`。
  var remote: RemotePaneReference?

  var herdrCore: HerdrCoreReference?

  /// 新しいセッションを作成する。
  /// - Parameters:
  ///   - id: セッション ID。省略時は自動生成。
  ///   - title: 初期タイトル。
  init(id: UUID = UUID(), title: String, remote: RemotePaneReference? = nil,
       herdrCore: HerdrCoreReference? = nil) {
    self.id = id
    self.title = title
    self.remote = remote
    self.herdrCore = herdrCore
  }
}
