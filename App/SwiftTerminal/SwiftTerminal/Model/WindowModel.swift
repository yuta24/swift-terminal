import Foundation
import Terminal
import TerminalSession

/// 単一ウィンドウ内のタブ（セッション）群を管理するモデル。
///
/// セッションの追加・削除・選択・並び替えを行い、
/// ``AppCoordinator`` を介したウィンドウ間転送にも対応する。
/// 各セッション内のペイン分割ツリーも管理する。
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
  /// セッションごとのスプリットツリー。未分割セッションはエントリなし。
  private(set) var splitTrees: [UUID: SplitNode] = [:]
  /// セッションごとのフォーカス中リーフ ID。
  private(set) var focusedLeafIDs: [UUID: UUID] = [:]
  /// リーフ ID ごとの作業ディレクトリ（OSC 7 由来）。
  private(set) var leafWorkingDirectories: [UUID: String] = [:]
  private(set) var leafTitles: [UUID: String] = [:]
  private(set) var leafProgramStatuses: [UUID: ProgramStatusRecords] = [:]
  private(set) var sidebarCollapsedSessionIDs: Set<UUID> = []
  /// 構造変化のバージョン。セッション・スプリットの追加・削除で増加する。
  private(set) var structuralVersion = 0
  /// Rex タブごとのズーム中リーフ（サーバーのレイアウトに従う）。
  private(set) var remoteZoomedLeaves: [UUID: UUID] = [:]
  /// Rex タブへの操作の送り先。`nil` ならローカルのみ。
  weak var remoteHandler: (any RemoteTabHandling)?
  @ObservationIgnored lazy var modHost = ModHost(model: self)
  private var sessionNumber = 0

  /// ウィンドウモデルを作成し、初期セッションを1つ追加する。
  init(id: UUID = UUID()) {
    self.id = id
    addSession()
  }

  /// 保存されたスナップショットからウィンドウモデルを復元する。
  init(restoring snapshot: WindowSnapshot) {
    id = snapshot.id
    sessions = snapshot.sessions
    selectedSessionID = snapshot.selectedSessionID
    splitTrees = snapshot.splitTrees
    focusedLeafIDs = snapshot.focusedLeafIDs
    leafWorkingDirectories = snapshot.workingDirectories ?? [:]
    sidebarCollapsedSessionIDs = Set(snapshot.sidebarCollapsedSessionIDs ?? []).intersection(sessions.map(\.id))
    sessionNumber = snapshot.sessionNumber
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
    let changed = selectedSessionID != id
    selectedSessionID = id
    bellSessionIDs.remove(id)
    if changed { acknowledgeProgramStatus(for: focusedLeaf(for: id)) }
  }

  /// 指定されたセッション（またはリーフ）にベルマークを付与する。
  /// 現在選択中のセッションには付与しない。
  func markBell(for leafOrSessionID: UUID) {
    let resolvedID: UUID
    if sessions.contains(where: { $0.id == leafOrSessionID }) {
      resolvedID = leafOrSessionID
    } else if let sid = sessionID(forLeaf: leafOrSessionID) {
      resolvedID = sid
    } else {
      return
    }
    guard resolvedID != selectedSessionID else { return }
    bellSessionIDs.insert(resolvedID)
  }

  /// 新しいセッションを追加し、選択状態にする。
  func addSession() {
    sessionNumber += 1
    let session = TerminalSession(title: "Terminal \(sessionNumber)")
    sessions.append(session)
    selectedSessionID = session.id
    structuralVersion += 1
  }

  /// Rex セッションを表示するタブを追加し、選択状態にする。`layout` があれば最初からそのペインで開く。
  @discardableResult
  func addRemoteSession(_ remote: RemotePaneReference, layout: RexWindowLayout? = nil) -> TerminalSession {
    let session = TerminalSession(title: "Rex: \(remote.label)", remote: remote)
    sessions.append(session)
    selectedSessionID = session.id
    if let layout { applyRemoteLayout(layout, for: session.id) }
    structuralVersion += 1
    return session
  }

  /// 選択中のタブが Rex タブかどうか。
  var isSelectedRemote: Bool {
    sessions.first { $0.id == selectedSessionID }?.remote != nil
  }

  private func remoteTab(forLeaf leafID: UUID) -> UUID? {
    guard let tab = sessionID(forLeaf: leafID),
          sessions.contains(where: { $0.id == tab && $0.remote != nil }) else { return nil }
    return tab
  }

  /// 指定されたセッションを閉じて除去する。
  /// - Parameter id: 閉じるセッションの ID。
  func closeSession(_ id: UUID) {
    guard let index = sessions.firstIndex(where: { $0.id == id }) else { return }
    if sessions[index].remote != nil { remoteHandler?.remoteTabClosed(id) }
    remoteZoomedLeaves.removeValue(forKey: id)
    let leafIDs = splitTrees[id]?.allLeafIDs ?? [id]
    sessions.remove(at: index)
    bellSessionIDs.remove(id)
    splitTrees.removeValue(forKey: id)
    focusedLeafIDs.removeValue(forKey: id)
    sidebarCollapsedSessionIDs.remove(id)
    for leafID in leafIDs {
      removeLeafState(leafID)
    }
    fixupSelection(afterRemovalOf: id, at: index)
    structuralVersion += 1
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

  /// リーフのタイトルを記録し、既存の条件を満たす通知はタブ名にも反映する。
  func updateTitle(_ title: String, for leafOrSessionID: UUID) {
    guard let resolvedID = sessionID(forLeaf: leafOrSessionID) else { return }
    storeLeafTitle(title, for: leafOrSessionID)
    let focusedLeaf = focusedLeafIDs[resolvedID] ?? resolvedID
    guard leafOrSessionID == focusedLeaf || leafOrSessionID == resolvedID else { return }
    guard let index = sessions.firstIndex(where: { $0.id == resolvedID }) else { return }
    sessions[index].title = title
  }

  func storeLeafTitle(_ title: String, for leafID: UUID) {
    guard let tab = sessionID(forLeaf: leafID), splitTrees[tab]?.contains(leafID) ?? (tab == leafID) else { return }
    leafTitles[leafID] = title.isEmpty ? nil : title
  }

  func toggleSidebarPanes(for sessionID: UUID) {
    guard sessions.contains(where: { $0.id == sessionID }) else { return }
    sidebarCollapsedSessionIDs.formSymmetricDifference([sessionID])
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
    structuralVersion += 1
  }

  /// セッションをこのウィンドウから分離して返す。
  /// - Parameter id: 分離するセッションの ID。
  /// - Returns: 分離された ``TerminalSession``。見つからない場合は `nil`。
  func detachSession(_ id: UUID) -> TerminalSession? {
    guard let index = sessions.firstIndex(where: { $0.id == id }) else { return nil }
    let leafIDs = splitTrees[id]?.allLeafIDs ?? [id]
    let session = sessions.remove(at: index)
    bellSessionIDs.remove(id)
    splitTrees.removeValue(forKey: id)
    focusedLeafIDs.removeValue(forKey: id)
    sidebarCollapsedSessionIDs.remove(id)
    for leafID in leafIDs {
      removeLeafState(leafID)
    }
    fixupSelection(afterRemovalOf: id, at: index)
    structuralVersion += 1
    return session
  }

  /// セッションをこのウィンドウに挿入し、選択状態にする。
  /// - Parameters:
  ///   - session: 挿入するセッション。
  ///   - index: 挿入位置。`nil` の場合は末尾に追加。
  func attachSession(_ session: TerminalSession, at index: Int? = nil, sidebarPanesCollapsed: Bool = false) {
    let insertIndex = min(index ?? sessions.count, sessions.count)
    sessions.insert(session, at: insertIndex)
    if sidebarPanesCollapsed { sidebarCollapsedSessionIDs.insert(session.id) }
    selectedSessionID = session.id
    structuralVersion += 1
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

// MARK: - Split Operations

extension WindowModel {
  /// リーフを指定方向に分割する。
  func splitLeaf(_ leafID: UUID, direction: ghostty_action_split_direction_e) {
    guard let sessionID = sessionID(forLeaf: leafID) else { return }
    if let tab = remoteTab(forLeaf: leafID) {
      // Rex: the server splits; the new layout comes back with its next view.
      let vertical = direction == GHOSTTY_SPLIT_DIRECTION_DOWN || direction == GHOSTTY_SPLIT_DIRECTION_UP
      let after = direction == GHOSTTY_SPLIT_DIRECTION_RIGHT || direction == GHOSTTY_SPLIT_DIRECTION_DOWN
      remoteHandler?.remoteSplit(tab: tab, leaf: leafID, direction: vertical ? .vertical : .horizontal,
                                 placeNewAfter: after)
      return
    }

    let splitDirection: SplitNode.Direction
    let placeNewRight: Bool
    switch direction {
    case GHOSTTY_SPLIT_DIRECTION_RIGHT:
      splitDirection = .horizontal
      placeNewRight = true
    case GHOSTTY_SPLIT_DIRECTION_DOWN:
      splitDirection = .vertical
      placeNewRight = true
    case GHOSTTY_SPLIT_DIRECTION_LEFT:
      splitDirection = .horizontal
      placeNewRight = false
    case GHOSTTY_SPLIT_DIRECTION_UP:
      splitDirection = .vertical
      placeNewRight = false
    default:
      splitDirection = .horizontal
      placeNewRight = true
    }

    let newID = UUID()
    let currentTree = splitTrees[sessionID] ?? .leaf(id: sessionID)
    splitTrees[sessionID] = currentTree.inserting(
      newID: newID, at: leafID,
      direction: splitDirection, placeNewRight: placeNewRight
    )
    focusedLeafIDs[sessionID] = newID
    structuralVersion += 1
  }

  /// スプリット内のフォーカスを移動する。
  func gotoSplit(from leafID: UUID, direction: ghostty_action_goto_split_e) {
    guard let sessionID = sessionID(forLeaf: leafID) else { return }
    if let tab = remoteTab(forLeaf: leafID) {
      let move: RemoteFocusMove = switch direction {
      case GHOSTTY_GOTO_SPLIT_PREVIOUS: .previous
      case GHOSTTY_GOTO_SPLIT_LEFT: .left
      case GHOSTTY_GOTO_SPLIT_RIGHT: .right
      case GHOSTTY_GOTO_SPLIT_UP: .up
      case GHOSTTY_GOTO_SPLIT_DOWN: .down
      default: .next
      }
      remoteHandler?.remoteMoveFocus(tab: tab, from: leafID, move: move)
      return
    }
    let tree = splitTrees[sessionID] ?? .leaf(id: sessionID)

    let targetID: UUID? = switch direction {
    case GHOSTTY_GOTO_SPLIT_NEXT:
      tree.nextLeaf(after: leafID)
    case GHOSTTY_GOTO_SPLIT_PREVIOUS:
      tree.previousLeaf(before: leafID)
    case GHOSTTY_GOTO_SPLIT_LEFT:
      tree.directionalLeaf(from: leafID, direction: .left)
    case GHOSTTY_GOTO_SPLIT_RIGHT:
      tree.directionalLeaf(from: leafID, direction: .right)
    case GHOSTTY_GOTO_SPLIT_UP:
      tree.directionalLeaf(from: leafID, direction: .up)
    case GHOSTTY_GOTO_SPLIT_DOWN:
      tree.directionalLeaf(from: leafID, direction: .down)
    default:
      tree.nextLeaf(after: leafID)
    }
    if let targetID, targetID != focusedLeaf(for: sessionID) {
      setFocusedLeaf(targetID, for: sessionID)
    }
  }

  /// スプリット内のリーフを閉じる。最後のリーフならセッションごと閉じる。
  func closeSplitLeaf(_ leafID: UUID) {
    if let tab = remoteTab(forLeaf: leafID), tab != leafID {
      // Rex: close the block on the server; the pane (or the tab, with the last one) goes
      // when the new view arrives.
      remoteHandler?.remoteClose(tab: tab, leaf: leafID)
      return
    }
    guard let sessionID = sessionID(forLeaf: leafID) else {
      closeSession(leafID)
      return
    }

    guard let tree = splitTrees[sessionID] else {
      closeSession(sessionID)
      return
    }

    guard let newTree = tree.removing(leafID) else {
      closeSession(sessionID)
      return
    }

    let previousFocus = focusedLeaf(for: sessionID)
    let nextFocus = tree.siblingLeafID(of: leafID) ?? newTree.allLeafIDs.first
    if leafID == sessionID, let index = sessions.firstIndex(where: { $0.id == sessionID }) {
      sessions[index].herdrCore = nil
    }
    splitTrees[sessionID] = newTree
    removeLeafState(leafID)
    if previousFocus == leafID, let nextFocus {
      setFocusedLeaf(nextFocus, for: sessionID)
    }
    structuralVersion += 1
  }

  /// 指定セッションのフォーカス中リーフ ID を返す。
  func focusedLeaf(for sessionID: UUID) -> UUID {
    if let id = focusedLeafIDs[sessionID],
       splitTrees[sessionID]?.contains(id) == true {
      return id
    }
    if let tree = splitTrees[sessionID] {
      return tree.allLeafIDs.first ?? sessionID
    }
    return sessionID
  }

  /// フォーカス中のリーフを設定する。
  func setFocusedLeaf(_ leafID: UUID, for sessionID: UUID) {
    focusedLeafIDs[sessionID] = leafID
    if selectedSessionID == sessionID { acknowledgeProgramStatus(for: leafID) }
    if let tab = remoteTab(forLeaf: leafID), tab != leafID { remoteHandler?.remoteFocus(tab: tab, leaf: leafID) }
  }

  func selectPane(_ leafID: UUID) {
    guard let tab = sessionID(forLeaf: leafID), splitTrees[tab]?.contains(leafID) ?? (tab == leafID) else { return }
    setFocusedLeaf(leafID, for: tab)
    selectSession(tab)
    if !modHost.capturesFocus { modHost.restoreTerminalFocus?(.init(tab: tab, leaf: leafID)) }
  }

  /// フォーカス中の Rex ペインのズームを切り替える（サーバーが状態を持つ）。
  func toggleRemoteZoom() {
    guard let tab = selectedSessionID, let remote = remoteTab(forLeaf: tab) else { return }
    remoteHandler?.remoteToggleZoom(tab: remote, leaf: focusedLeaf(for: tab))
  }

  /// 選択中の Rex タブで直前に閉じたペインを戻す（サーバーが約 1 分間保持している間だけ）。
  func undoRemoteClose() {
    guard let tab = selectedSessionID, let remote = remoteTab(forLeaf: tab) else { return }
    remoteHandler?.remoteUndoClose(tab: remote)
  }

  /// Rex タブのディバイダー操作。ローカルのツリーは変えず、比率をサーバーへ送る。
  func setRemoteRatio(_ ratio: CGFloat, split: SplitNode.Split, for tab: UUID) {
    remoteHandler?.remoteSetRatio(tab: tab, split: split, ratio: ratio)
  }

  /// サーバーの `session.view` から作ったレイアウトを反映する。
  func applyRemoteLayout(_ layout: RexWindowLayout, for tabID: UUID) {
    guard sessions.contains(where: { $0.id == tabID }) else { return }
    let previousFocus = focusedLeaf(for: tabID)
    let old = splitTrees[tabID]
    var changed = false
    if old != layout.tree {
      for gone in (old?.allLeafIDs ?? [tabID]) where !layout.tree.contains(gone) {
        removeLeafState(gone)
      }
      splitTrees[tabID] = layout.tree
      changed = true
    }
    if let focused = layout.focusedLeaf {
      if focusedLeafIDs[tabID] != focused { focusedLeafIDs[tabID] = focused }
    } else if let current = focusedLeafIDs[tabID], !layout.tree.contains(current) {
      focusedLeafIDs[tabID] = layout.leaves.first
    } else if focusedLeafIDs[tabID] == nil {
      focusedLeafIDs[tabID] = layout.leaves.first
    }
    if remoteZoomedLeaves[tabID] != layout.zoomedLeaf { remoteZoomedLeaves[tabID] = layout.zoomedLeaf }
    let focused = focusedLeaf(for: tabID)
    if selectedSessionID == tabID, focused != previousFocus { acknowledgeProgramStatus(for: focused) }
    if changed { structuralVersion += 1 }
  }

  /// リーフの作業ディレクトリを更新する（OSC 7）。
  /// リーフが既に閉じられている場合は無視する。
  func updatePwd(_ pwd: String, for leafID: UUID) {
    guard containsLeaf(leafID) else { return }
    leafWorkingDirectories[leafID] = pwd
  }

  func updateProgramStatus(_ snapshot: ProgramStatusRecords, for leafID: UUID) {
    guard let tab = sessionID(forLeaf: leafID), splitTrees[tab]?.contains(leafID) ?? (tab == leafID) else { return }
    var records = snapshot
    if let previous = leafProgramStatuses[leafID] { records.retainAcknowledgements(from: previous) }
    leafProgramStatuses[leafID] = records
  }

  func acknowledgeProgramStatus(for leafID: UUID) {
    guard var records = leafProgramStatuses[leafID], records.acknowledgeFinished() else { return }
    leafProgramStatuses[leafID] = records
  }

  /// コマンド完了を処理する（OSC 133）。
  func handleCommandFinished(exitCode: Int16, duration: UInt64, for leafID: UUID) {
    modHost.commandFinished(exitCode: exitCode, duration: duration, pane: leafID)
  }

  /// 指定リーフが現在アクティブタブのフォーカス中ペインかどうか。
  func isLeafActiveAndFocused(_ leafID: UUID) -> Bool {
    guard let sessionID = sessionID(forLeaf: leafID) else { return false }
    return sessionID == selectedSessionID && focusedLeaf(for: sessionID) == leafID
  }

  /// 指定されたリーフ ID がこのウィンドウに存在するか判定する。
  private func containsLeaf(_ leafID: UUID) -> Bool {
    if sessions.contains(where: { $0.id == leafID }) { return true }
    return splitTrees.values.contains { $0.contains(leafID) }
  }

  private func removeLeafState(_ leafID: UUID) {
    leafTitles.removeValue(forKey: leafID)
    leafWorkingDirectories.removeValue(forKey: leafID)
    leafProgramStatuses.removeValue(forKey: leafID)
  }

  /// ディバイダーリサイズによるスプリットツリーの更新を反映する。
  func updateSplitTree(_ tree: SplitNode, for sessionID: UUID) {
    splitTrees[sessionID] = tree
    structuralVersion += 1
  }

  /// 現在の状態からスナップショットを生成する。
  func snapshot(frame: CGRect? = nil, workingDirectories: [UUID: String] = [:]) -> WindowSnapshot {
    WindowSnapshot(
      id: id,
      frame: frame,
      sessions: sessions,
      selectedSessionID: selectedSessionID,
      splitTrees: splitTrees,
      focusedLeafIDs: focusedLeafIDs,
      sessionNumber: sessionNumber,
      workingDirectories: workingDirectories.isEmpty ? nil : workingDirectories,
      sidebarCollapsedSessionIDs: sidebarCollapsedSessionIDs.isEmpty
        ? nil : sessions.map(\.id).filter { sidebarCollapsedSessionIDs.contains($0) }
    )
  }

  /// リーフ ID からそれを含むセッション ID を検索する。
  private func sessionID(forLeaf leafID: UUID) -> UUID? {
    if sessions.contains(where: { $0.id == leafID }) {
      return leafID
    }
    for (sessionID, tree) in splitTrees where tree.contains(leafID) {
      return sessionID
    }
    return nil
  }
}
