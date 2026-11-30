import AppKit
import Foundation
import Terminal
import UserNotifications

/// アプリケーション全体のウィンドウとセッションを管理するコーディネーター。
///
/// 複数ウィンドウの作成・削除、セッション番号の採番、
/// ウィンドウ間のタブ転送を統括する。
@Observable
final class AppCoordinator {
  /// ウィンドウ ID をキーとするウィンドウモデルの辞書。
  private(set) var windowModels: [UUID: WindowModel] = [:]
  /// ウィンドウの作成順序を保持する配列。
  private var windowOrder: [UUID] = []

  private var containers: [UUID: WeakRef<TerminalContainerView>] = [:]
  private var pendingTransfers: [UUID: TerminalView] = [:]
  /// ウィンドウ ID ごとの最新フレーム。
  private(set) var windowFrames: [UUID: CGRect] = [:]
  /// 復元時に一度だけ適用するフレーム。
  private var savedWindowFrames: [UUID: CGRect] = [:]
  /// デバウンス付き保存タスク。
  private var saveTask: Task<Void, Never>?
  /// アプリ終了中フラグ。終了中は追加の保存を抑制する。
  private var isTerminating = false
  /// セッション保存が有効かどうか。`false` の場合は保存をスキップする。
  var sessionPersistenceEnabled = true
  /// Rex タブごとのコントローラー（タブ ID がキー）。
  private var rexControllers: [UUID: RexTabController] = [:]
  @ObservationIgnored private var agentStatusNotifier: AgentStatusNotifier?
  @ObservationIgnored private var pendingAgentNotification: AgentNotificationTarget?

  /// 新しいウィンドウモデルを作成し、管理下に追加する。
  /// - Returns: 作成された ``WindowModel``。
  @discardableResult
  func createWindow(id: UUID = UUID()) -> WindowModel {
    if let existing = windowModels[id] { return existing }
    let model = WindowModel(id: id)
    model.remoteHandler = self
    model.agentStatusNotifier = agentStatusNotifier
    windowModels[model.id] = model
    windowOrder.append(model.id)
    return model
  }

  /// 指定されたウィンドウを管理から除去する。
  /// - Parameter id: 除去するウィンドウの ID。
  func removeWindow(_ id: UUID) {
    if pendingAgentNotification?.windowID == id { pendingAgentNotification = nil }
    containers.removeValue(forKey: id)
    windowFrames.removeValue(forKey: id)
    savedWindowFrames.removeValue(forKey: id)
    windowOrder.removeAll { $0 == id }
    guard let model = windowModels.removeValue(forKey: id) else { return }
    let sessionIDs = Set(model.sessions.map(\.id))
    for sessionID in sessionIDs {
      if let agentStatusNotifier {
        for paneID in model.splitTrees[sessionID]?.allLeafIDs ?? [sessionID] {
          agentStatusNotifier.close(.init(windowID: id, paneID: paneID))
        }
      }
      remoteTabClosed(sessionID)
      if let view = pendingTransfers.removeValue(forKey: sessionID) {
        view.teardown()
      }
    }
  }

  /// 指定された ID のウィンドウモデルを返す。
  func windowModel(for id: UUID) -> WindowModel? {
    windowModels[id]
  }

  func modelForKeyWindow() -> WindowModel? {
    guard let keyWindow = NSApp?.keyWindow else { return nil }
    let id = containers.first { $0.value.value?.window === keyWindow }?.key
    return id.flatMap(windowModel(for:))
  }

  func configureAgentNotifications(
    settings: AppSettings,
    center: any AgentNotificationCenter = UNUserNotificationCenter.current(),
    clock: AgentNotificationClock = .continuous,
    isAppActive: @escaping () -> Bool = { NSApp?.isActive == true },
    isKeyWindow: ((UUID) -> Bool)? = nil
  ) {
    agentStatusNotifier = AgentStatusNotifier(center: center, clock: clock) { [weak self] target in
      guard let self, let model = windowModels[target.windowID],
            let windowIndex = windowOrder.firstIndex(of: target.windowID),
            let tabID = model.paneSessionID(for: target.paneID),
            let tabIndex = model.sessions.firstIndex(where: { $0.id == tabID }) else { return nil }
      let windowIsKey = isKeyWindow?(target.windowID) ??
        (containers[target.windowID]?.value?.window?.isKeyWindow == true)
      return AgentNotificationPolicy.Context(
        isFocused: isAppActive() && windowIsKey && model.isLeafActiveAndFocused(target.paneID),
        settings: settings.agentNotifications,
        origin: "Window \(windowIndex + 1) · Tab \(tabIndex + 1)",
        tabName: model.sessions[tabIndex].title,
        paneName: model.sidebarPaneTitle(for: target.paneID)
      )
    }
  }

  func openAgentNotification(
    _ target: AgentNotificationTarget,
    activate: () -> Void = { NSApp?.activate() },
    showWindow: ((UUID) -> Void)? = nil
  ) {
    activate()
    pendingAgentNotification = nil
    guard let model = windowModels[target.windowID], model.paneSessionID(for: target.paneID) != nil else { return }
    if let showWindow {
      showWindow(target.windowID)
    } else if let window = containers[target.windowID]?.value?.window {
      presentAgentNotificationWindow(window)
    } else {
      pendingAgentNotification = target
    }
    model.selectPane(target.paneID)
  }

  func terminalWindowDidAttach(_ window: NSWindow, id: UUID) {
    terminalWindowDidAttach(id: id) { presentAgentNotificationWindow(window) }
  }

  func terminalWindowDidAttach(id: UUID, present: () -> Void) {
    guard let target = pendingAgentNotification, target.windowID == id else { return }
    pendingAgentNotification = nil
    guard windowModels[id]?.paneSessionID(for: target.paneID) != nil else { return }
    present()
  }

  private func presentAgentNotificationWindow(_ window: NSWindow) {
    if window.isMiniaturized { window.deminiaturize(nil) }
    window.makeKeyAndOrderFront(nil)
  }

  /// 指定されたセッションを含むウィンドウモデルを検索して返す。
  func windowModel(containingSession sessionID: UUID) -> WindowModel? {
    windowModels.values.first { model in
      model.sessions.contains(where: { $0.id == sessionID })
    }
  }

  /// ターミナルコンテナビューをウィンドウ ID に紐づけて登録する。
  func registerContainer(_ container: TerminalContainerView, for windowID: UUID) {
    containers[windowID] = WeakRef(container)
  }

  /// 保留中のビュー転送を消費して返す。
  /// - Parameter sessionID: 対象セッションの ID。
  /// - Returns: 転送対象の ``TerminalView``。保留がなければ `nil`。
  func consumePendingTransfer(for sessionID: UUID) -> TerminalView? {
    pendingTransfers.removeValue(forKey: sessionID)
  }

  /// セッションを別のウィンドウに転送、または同一ウィンドウ内で並び替える。
  /// - Parameters:
  ///   - sessionID: 転送するセッションの ID。
  ///   - sourceWindowID: 転送元ウィンドウの ID。
  ///   - destWindowID: 転送先ウィンドウの ID。
  ///   - index: 転送先での挿入位置。
  func transferSession(
    _ sessionID: UUID,
    from sourceWindowID: UUID,
    to destWindowID: UUID,
    at index: Int
  ) {
    guard let sourceModel = windowModels[sourceWindowID],
          let destModel = windowModels[destWindowID]
    else { return }

    if let sourceContainer = containers[sourceWindowID]?.value,
       let view = sourceContainer.detachView(for: sessionID) {
      pendingTransfers[sessionID] = view
    }

    var adjustedIndex = index
    if sourceWindowID == destWindowID,
       let sourceIndex = sourceModel.sessions.firstIndex(where: { $0.id == sessionID }),
       sourceIndex < index {
      adjustedIndex -= 1
    }

    let leafIDs = sourceModel.splitTrees[sessionID]?.allLeafIDs ?? [sessionID]
    let transferredStatuses = sourceModel.leafProgramStatuses.filter { leafIDs.contains($0.key) }
    let transferredTitles = sourceModel.leafTitles.filter { leafIDs.contains($0.key) }
    let sidebarPanesCollapsed = sourceModel.sidebarCollapsedSessionIDs.contains(sessionID)
    var transferredPwds: [UUID: String] = [:]
    for leafID in leafIDs {
      if let pwd = sourceModel.leafWorkingDirectories[leafID] {
        transferredPwds[leafID] = pwd
      }
    }

    guard let session = sourceModel.detachSession(sessionID) else {
      if let view = pendingTransfers.removeValue(forKey: sessionID) {
        view.teardown()
      }
      return
    }

    destModel.attachSession(session, at: adjustedIndex, sidebarPanesCollapsed: sidebarPanesCollapsed)
    if let layout = rexControllers[sessionID]?.layout {
      // The split tree does not travel with the tab; the server's layout is the source of truth.
      destModel.applyRemoteLayout(layout, for: sessionID)
    }
    for (leafID, pwd) in transferredPwds {
      destModel.updatePwd(pwd, for: leafID)
    }
    for (leafID, title) in transferredTitles {
      destModel.storeLeafTitle(title, for: leafID)
    }
    for leafID in leafIDs {
      let source = AgentNotificationTarget(windowID: sourceWindowID, paneID: leafID)
      if destModel.paneSessionID(for: leafID) == sessionID {
        agentStatusNotifier?.transfer(source, to: .init(windowID: destWindowID, paneID: leafID))
      } else {
        agentStatusNotifier?.close(source)
      }
    }
    for (leafID, records) in transferredStatuses {
      destModel.updateProgramStatus(records, for: leafID)
    }
  }
}

// MARK: - State Restoration

extension AppCoordinator {
  /// ウィンドウフレームを更新する。
  func updateWindowFrame(_ frame: CGRect, for windowID: UUID) {
    windowFrames[windowID] = frame
  }

  /// 復元用に保存されたフレームを一度だけ消費して返す。
  func consumeSavedFrame(for windowID: UUID) -> CGRect? {
    savedWindowFrames.removeValue(forKey: windowID)
  }

  /// アプリケーション全体のスナップショットを生成する。
  func snapshot() -> AppSnapshot {
    let windowSnapshots = windowOrder.compactMap { id -> WindowSnapshot? in
      guard let model = windowModels[id] else { return nil }
      let liveCwds = containers[id]?.value?.allWorkingDirectories() ?? [:]
      let mergedCwds = model.leafWorkingDirectories.merging(liveCwds) { _, live in live }
      return model.snapshot(frame: windowFrames[id], workingDirectories: mergedCwds)
    }
    return AppSnapshot(windows: windowSnapshots)
  }

  /// スナップショットからウィンドウモデル群を復元する。
  /// - Returns: 復元されたウィンドウの ID 配列。
  @discardableResult
  func restore(from snapshot: AppSnapshot) -> [UUID] {
    var restoredIDs: [UUID] = []
    for windowSnapshot in snapshot.windows {
      guard !windowSnapshot.sessions.isEmpty else { continue }
      var validated = windowSnapshot
      if let selected = validated.selectedSessionID,
         !validated.sessions.contains(where: { $0.id == selected }) {
        validated.selectedSessionID = validated.sessions.first?.id
      }
      let model = WindowModel(restoring: validated)
      model.remoteHandler = self
      model.agentStatusNotifier = agentStatusNotifier
      windowModels[model.id] = model
      windowOrder.append(model.id)
      startRemoteTabs(in: model)
      if let frame = validated.frame {
        savedWindowFrames[model.id] = frame
      }
      restoredIDs.append(model.id)
    }
    return restoredIDs
  }

  /// アプリ終了開始時に呼び出し、全ウィンドウが閉じる前に状態を保存する。
  func beginTermination() {
    saveState()
    isTerminating = true
    agentStatusNotifier?.stop()
  }

  /// 現在の状態を即座に保存する。全ウィンドウが閉じた場合は保存ファイルを削除する。
  func saveState() {
    guard !isTerminating else { return }
    guard sessionPersistenceEnabled else {
      SessionStore.clear()
      return
    }
    let snap = snapshot()
    if snap.windows.isEmpty {
      SessionStore.clear()
    } else {
      SessionStore.save(snap)
    }
  }

  /// デバウンス付きで保存をスケジュールする。
  func scheduleSave() {
    guard !isTerminating else { return }
    saveTask?.cancel()
    saveTask = Task {
      try? await Task.sleep(for: .milliseconds(500))
      guard !Task.isCancelled else { return }
      saveState()
    }
  }
}

// MARK: - Rex tabs

extension AppCoordinator: RemoteTabHandling {
  /// Rex セッションを新しいタブで開く。`layout` はピッカーが読んだサーバーのレイアウト。
  func openRexSession(_ remote: RemotePaneReference, layout: RexWindowLayout?, in model: WindowModel) {
    let session = model.addRemoteSession(remote, layout: layout)
    startController(for: session)
  }

  /// 復元されたタブのうち Rex のものを接続する。セッションが無ければタブは静かに閉じる。
  func startRemoteTabs(in model: WindowModel) {
    for session in model.sessions where session.remote != nil {
      startController(for: session)
    }
  }

  private func startController(for session: TerminalSession) {
    guard rexControllers[session.id] == nil, let remote = session.remote else { return }
    let controller = RexTabController(tabID: session.id, remote: remote)
    controller.onLayout = { [weak self] tabID, layout in
      self?.windowModel(containingSession: tabID)?.applyRemoteLayout(layout, for: tabID)
    }
    controller.onEnded = { [weak self] tabID in
      self?.windowModel(containingSession: tabID)?.closeSession(tabID)
    }
    rexControllers[session.id] = controller
    controller.start()
  }

  func remoteTabClosed(_ tab: UUID) {
    rexControllers.removeValue(forKey: tab)?.stop()
  }

  func remoteSplit(tab: UUID, leaf: UUID, direction: SplitNode.Direction, placeNewAfter: Bool) {
    rexControllers[tab]?.split(leaf: leaf, direction: direction, placeNewAfter: placeNewAfter)
  }

  func remoteMoveFocus(tab: UUID, from leaf: UUID, move: RemoteFocusMove) {
    rexControllers[tab]?.moveFocus(from: leaf, move: move)
  }

  func remoteFocus(tab: UUID, leaf: UUID) {
    rexControllers[tab]?.focus(leaf: leaf)
  }

  func remoteClose(tab: UUID, leaf: UUID) {
    rexControllers[tab]?.close(leaf: leaf)
  }

  func remoteUndoClose(tab: UUID) {
    rexControllers[tab]?.undoClose()
  }

  func remoteToggleZoom(tab: UUID, leaf: UUID) {
    rexControllers[tab]?.toggleZoom(leaf: leaf)
  }

  func remoteSetRatio(tab: UUID, split: SplitNode.Split, ratio: CGFloat) {
    rexControllers[tab]?.setRatio(split: split, ratio: ratio)
  }
}

/// オブジェクトへの弱参照を保持するラッパー。
private final class WeakRef<T: AnyObject> {
  weak var value: T?
  init(_ value: T) {
    self.value = value
  }
}
