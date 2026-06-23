import Foundation

/// 単一ウィンドウ内のタブ（セッション）群を管理するモデル。
///
/// セッションの追加・削除・選択・並び替えを行い、
/// ``AppCoordinator`` を介したウィンドウ間転送にも対応する。
@Observable
final class WindowModel: Identifiable {
  /// ウィンドウの一意な識別子。
  let id: UUID
  /// 現在選択されているセッションの ID。
  private(set) var selectedSessionID: UUID?
  /// このウィンドウに属するセッションの配列。
  private(set) var sessions: [TerminalSession] = []
  /// ホバー中の URL。
  var hoverUrl: String?
  /// ベルが鳴った未確認セッションの ID。
  private(set) var bellSessionIDs: Set<UUID> = []
  private var sessionNumber = 0

  /// ウィンドウモデルを作成し、初期セッションを1つ追加する。
  init(id: UUID = UUID()) {
    self.id = id
    addSession()
  }

  /// セッションが空かどうか。
  var isEmpty: Bool {
    sessions.isEmpty
  }

  /// 現在選択されているセッションのタイトル。未選択の場合は `"Terminal"`。
  var activeTitle: String {
    guard let selectedSessionID,
          let session = sessions.first(where: { $0.id == selectedSessionID })
    else { return "Terminal" }
    return session.title
  }

  /// 指定されたセッションを選択状態にする。
  /// - Parameter id: 選択するセッションの ID。
  func selectSession(_ id: UUID) {
    selectedSessionID = id
    bellSessionIDs.remove(id)
  }

  /// 指定されたセッションにベルマークを付与する。
  /// 現在選択中のセッションには付与しない。
  func markBell(for sessionID: UUID) {
    guard sessionID != selectedSessionID,
          sessions.contains(where: { $0.id == sessionID })
    else { return }
    bellSessionIDs.insert(sessionID)
  }

  /// 新しいセッションを追加し、選択状態にする。
  func addSession() {
    sessionNumber += 1
    let session = TerminalSession(title: "Terminal \(sessionNumber)")
    sessions.append(session)
    selectedSessionID = session.id
  }

  /// 指定されたセッションを閉じて除去する。
  /// - Parameter id: 閉じるセッションの ID。
  func closeSession(_ id: UUID) {
    guard let index = sessions.firstIndex(where: { $0.id == id }) else { return }
    sessions.remove(at: index)
    bellSessionIDs.remove(id)
    fixupSelection(afterRemovalOf: id, at: index)
  }

  /// 次のタブを選択する。末尾の場合は先頭に循環する。
  func selectNext() {
    guard let id = selectedSessionID,
          let index = sessions.firstIndex(where: { $0.id == id }) else { return }
    selectSession(sessions[(index + 1) % sessions.count].id)
  }

  /// 前のタブを選択する。先頭の場合は末尾に循環する。
  func selectPrevious() {
    guard let id = selectedSessionID,
          let index = sessions.firstIndex(where: { $0.id == id }) else { return }
    selectSession(sessions[(index - 1 + sessions.count) % sessions.count].id)
  }

  /// セッションのタイトルを更新する。
  /// - Parameters:
  ///   - title: 新しいタイトル。
  ///   - sessionID: 対象セッションの ID。
  func updateTitle(_ title: String, for sessionID: UUID) {
    guard let index = sessions.firstIndex(where: { $0.id == sessionID }) else { return }
    sessions[index].title = title
  }

  /// 同一ウィンドウ内でセッションを移動する。
  /// - Parameters:
  ///   - id: 移動するセッションの ID。
  ///   - toIndex: 移動先のインデックス。
  func moveSession(_ id: UUID, toIndex: Int) {
    guard let fromIndex = sessions.firstIndex(where: { $0.id == id }),
          fromIndex != toIndex
    else { return }
    let session = sessions.remove(at: fromIndex)
    let adjusted = min(toIndex > fromIndex ? toIndex - 1 : toIndex, sessions.count)
    sessions.insert(session, at: adjusted)
  }

  /// セッションをこのウィンドウから分離して返す。
  /// - Parameter id: 分離するセッションの ID。
  /// - Returns: 分離された ``TerminalSession``。見つからない場合は `nil`。
  func detachSession(_ id: UUID) -> TerminalSession? {
    guard let index = sessions.firstIndex(where: { $0.id == id }) else { return nil }
    let session = sessions.remove(at: index)
    bellSessionIDs.remove(id)
    fixupSelection(afterRemovalOf: id, at: index)
    return session
  }

  /// セッションをこのウィンドウに挿入し、選択状態にする。
  /// - Parameters:
  ///   - session: 挿入するセッション。
  ///   - index: 挿入位置。`nil` の場合は末尾に追加。
  func attachSession(_ session: TerminalSession, at index: Int? = nil) {
    let insertIndex = min(index ?? sessions.count, sessions.count)
    sessions.insert(session, at: insertIndex)
    selectedSessionID = session.id
  }

  /// セッション削除後に選択状態を修正する。
  private func fixupSelection(afterRemovalOf id: UUID, at removedIndex: Int) {
    guard selectedSessionID == id else { return }
    if sessions.isEmpty {
      selectedSessionID = nil
    } else {
      selectSession(sessions[min(removedIndex, sessions.count - 1)].id)
    }
  }
}
