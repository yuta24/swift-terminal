import Foundation
import Terminal

/// アプリケーション全体の復元用スナップショット。
struct AppSnapshot: Codable {
  /// スキーマバージョン。将来的なマイグレーション用。
  var version: Int = 1
  /// 復元対象ウィンドウの配列（順序保持）。
  var windows: [WindowSnapshot]
}

/// 単一ウィンドウの復元状態。
struct WindowSnapshot: Codable {
  var id: UUID
  var frame: CGRect?
  var sessions: [TerminalSession]
  var selectedSessionID: UUID?
  var splitTrees: [UUID: SplitNode]
  var focusedLeafIDs: [UUID: UUID]
  var sessionNumber: Int
  /// リーフごとの作業ディレクトリ。
  var workingDirectories: [UUID: String]?
  var sidebarCollapsedSessionIDs: [UUID]?
}
