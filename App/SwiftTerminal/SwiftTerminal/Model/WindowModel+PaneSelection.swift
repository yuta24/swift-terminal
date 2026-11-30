import Foundation
import Terminal

extension WindowModel {
  func selectPane(_ leafID: UUID) {
    guard let tab = paneSessionID(for: leafID) else { return }
    setFocusedLeaf(leafID, for: tab)
    selectSession(tab)
    if !modHost.capturesFocus { modHost.restoreTerminalFocus?(.init(tab: tab, leaf: leafID)) }
  }

  /// 指定リーフが現在アクティブタブのフォーカス中ペインかどうか。
  func isLeafActiveAndFocused(_ leafID: UUID) -> Bool {
    guard let sessionID = sessionID(forLeaf: leafID) else { return false }
    return sessionID == selectedSessionID && focusedLeaf(for: sessionID) == leafID
  }

  /// リーフ ID からそれを含むセッション ID を検索する。
  func sessionID(forLeaf leafID: UUID) -> UUID? {
    if sessions.contains(where: { $0.id == leafID }) {
      return leafID
    }
    for (sessionID, tree) in splitTrees where tree.contains(leafID) {
      return sessionID
    }
    return nil
  }

  func paneSessionID(for leafID: UUID) -> UUID? {
    guard let tab = sessionID(forLeaf: leafID), splitTrees[tab]?.contains(leafID) ?? (tab == leafID) else { return nil }
    return tab
  }
}
