import SwiftUI
import Terminal
import TerminalSession

/// ``TerminalContainerView`` を SwiftUI に橋渡しする `NSViewRepresentable`。
///
/// ``WindowModel`` のセッション状態に応じて ``TerminalView`` の
/// 生成・表示切替・破棄を行う。
struct TerminalContainerRepresentable: NSViewRepresentable {
  let model: WindowModel
  let coordinator: AppCoordinator
  let settings: AppSettings

  func makeCoordinator() -> ModelBinder {
    ModelBinder()
  }

  func makeNSView(context: Context) -> TerminalContainerView {
    let container = TerminalContainerView()
    context.coordinator.bind(container, model: model, settings: settings, appCoordinator: coordinator)
    return container
  }

  func updateNSView(_ container: TerminalContainerView, context: Context) {
    // SwiftUI は同じ NSView を別の ``WindowModel`` に付け替えて再利用することがある。
    // 毎回 bind し直さないとコールバックが古いモデルを指したままになる。
    context.coordinator.bind(container, model: model, settings: settings, appCoordinator: coordinator)

    container.update(
      sessions: model.sessions,
      selectedID: model.selectedSessionID,
      splitTrees: model.splitTrees,
      focusedLeafIDs: model.focusedLeafIDs,
      consumePending: { coordinator.consumePendingTransfer(for: $0) },
      workingDirectories: model.leafWorkingDirectories,
      remoteZoomedLeaves: model.remoteZoomedLeaves
    )
    container.updateScrollbarVisibility(settings.showScrollbar)
  }

  static func dismantleNSView(_ nsView: TerminalContainerView, coordinator: ModelBinder) {
    nsView.teardownAll()
  }
}

/// ``TerminalContainerView`` のコールバックが常に現在の ``WindowModel`` を
/// 参照するようにするための中継。
///
/// コールバックのクロージャはモデルを直接キャプチャせずこの中継を経由するため、
/// SwiftUI が NSView を別のモデルに付け替えても向き先が追従する。
@MainActor
final class ModelBinder {
  private weak var model: WindowModel?
  private weak var settings: AppSettings?
  private var isWired = false
  private var registeredWindowID: UUID?

  func bind(
    _ container: TerminalContainerView,
    model: WindowModel,
    settings: AppSettings,
    appCoordinator: AppCoordinator
  ) {
    self.model = model
    self.settings = settings

    if registeredWindowID != model.id {
      container.isFirstModelUpdate = true
      registeredWindowID = model.id
      appCoordinator.registerContainer(container, for: model.id)
      let host = model.modHost
      container.allowsTerminalFocus = { [weak host] in host?.capturesFocus != true }
      host.suspendTerminalFocus = { [weak container] in container?.suspendTerminalFocus() }
      host.restoreTerminalFocus = { [weak container] pane in container?.restoreTerminalFocus(pane) }
    }

    guard !isWired else { return }
    isWired = true
    wireCallbacks(container)
  }

  private func wireCallbacks(_ container: TerminalContainerView) {
    container.onLeafClose = { [weak self] leafID in
      self?.model?.closeSplitLeaf(leafID)
    }
    container.onTitleUpdate = { [weak self] title, sessionID in
      self?.model?.updateTitle(title, for: sessionID)
    }
    container.onHoverUrlUpdate = { [weak self] url in
      self?.model?.hoverUrl = url
    }
    container.onBell = { [weak self] sessionID in
      self?.model?.markBell(for: sessionID)
    }
    container.onNewSplit = { [weak self] leafID, direction in
      self?.model?.splitLeaf(leafID, direction: direction)
    }
    container.onGotoSplit = { [weak self] leafID, direction in
      self?.model?.gotoSplit(from: leafID, direction: direction)
    }
    container.onTreeUpdate = { [weak self] sessionID, updatedTree in
      self?.model?.updateSplitTree(updatedTree, for: sessionID)
    }
    container.onRemoteRatio = { [weak self] sessionID, split, ratio in
      self?.model?.setRemoteRatio(ratio, split: split, for: sessionID)
    }
    container.onFocusChange = { [weak self] sessionID, leafID in
      self?.model?.setFocusedLeaf(leafID, for: sessionID)
    }
    container.onTerminalFocused = { [weak self] leafID in
      if let model = self?.model, model.isLeafActiveAndFocused(leafID) { model.acknowledgeProgramStatus(for: leafID) }
    }
    container.onPwdChange = { [weak self] pwd, leafID in
      self?.model?.updatePwd(pwd, for: leafID)
    }
    container.onProgramStatus = { [weak self] records, leafID in
      self?.model?.updateProgramStatus(records, for: leafID)
    }
    container.onCommandFinished = { [weak self] exitCode, duration, leafID in
      guard let self else { return }
      model?.handleCommandFinished(exitCode: exitCode, duration: duration, for: leafID)
      CommandNotifier.notifyIfNeeded(
        exitCode: exitCode,
        durationNanoseconds: duration,
        leafID: leafID,
        model: model,
        threshold: settings?.notifyAfterSeconds
      )
    }
    container.onDesktopNotification = { title, body, _ in
      CommandNotifier.sendDesktopNotification(title: title, body: body)
    }
  }
}

/// 複数のタブ（セッション）を管理し、選択タブの SplitContainerView を表示するコンテナ。
class TerminalContainerView: NSView {
  private var splitContainers: [UUID: SplitContainerView] = [:]
  private var detachedIDs: Set<UUID> = []
  private var currentSelectedID: UUID?
  private var pendingTerminalFocus: ModHost.Pane?
  var allowsTerminalFocus: (() -> Bool)?

  fileprivate var isFirstModelUpdate = false
  var onLeafClose: ((UUID) -> Void)?
  var onTitleUpdate: ((String, UUID) -> Void)?
  var onHoverUrlUpdate: ((String?) -> Void)?
  var onBell: ((UUID) -> Void)?
  var onNewSplit: ((UUID, ghostty_action_split_direction_e) -> Void)?
  var onGotoSplit: ((UUID, ghostty_action_goto_split_e) -> Void)?
  var onTreeUpdate: ((UUID, SplitNode) -> Void)?
  var onFocusChange: ((UUID, UUID) -> Void)?
  var onTerminalFocused: ((UUID) -> Void)?
  var onRemoteRatio: ((UUID, SplitNode.Split, CGFloat) -> Void)?
  var onPwdChange: ((String, UUID) -> Void)?
  var onProgramStatus: ((ProgramStatusRecords, UUID) -> Void)?
  var onCommandFinished: ((Int16, UInt64, UUID) -> Void)?
  var onDesktopNotification: ((String, String, UUID) -> Void)?

  func update(
    sessions: [TerminalSession],
    selectedID: UUID?,
    splitTrees: [UUID: SplitNode],
    focusedLeafIDs: [UUID: UUID],
    consumePending: ((UUID) -> TerminalView?)? = nil,
    workingDirectories: [UUID: String] = [:],
    remoteZoomedLeaves: [UUID: UUID] = [:]
  ) {
    let sessionIDs = Set(sessions.map(\.id))
    let remotePanes = Self.remotePanes(in: sessions, trees: splitTrees)
    let remoteTabs = Set(sessions.filter { $0.remote != nil }.map(\.id))

    for id in splitContainers.keys where !sessionIDs.contains(id) {
      if detachedIDs.contains(id) {
        splitContainers.removeValue(forKey: id)
        detachedIDs.remove(id)
        continue
      }
      splitContainers[id]?.teardownAll()
      splitContainers[id]?.removeFromSuperview()
      splitContainers.removeValue(forKey: id)
    }

    for session in sessions where splitContainers[session.id] == nil {
      splitContainers[session.id] = makeContainer(for: session, restored: isFirstModelUpdate)
    }

    isFirstModelUpdate = false

    for (sessionID, sc) in splitContainers {
      let isSelected = sessionID == selectedID
      sc.remotePanes = remotePanes
      sc.zoomedLeafID = remoteZoomedLeaves[sessionID]
      sc.onRemoteRatio = remoteTabs.contains(sessionID) ? { [weak self] split, ratio in
        self?.onRemoteRatio?(sessionID, split, ratio)
      } : nil
      let node = splitTrees[sessionID] ?? .leaf(id: sessionID)
      let focusedID = focusedLeafIDs[sessionID] ?? sessionID

      if isSelected {
        if sc.superview !== self {
          addSubview(sc)
          sc.frame = bounds
        }
        sc.isHidden = false
        sc.update(
          node: node,
          focusedID: focusedID,
          consumePending: consumePending,
          workingDirectories: workingDirectories
        )
      } else {
        sc.isHidden = true
        sc.update(node: node, focusedID: nil, consumePending: consumePending, workingDirectories: workingDirectories)
        sc.setAllOccluded(true)
      }
    }

    if selectedID != currentSelectedID {
      currentSelectedID = selectedID
      onHoverUrlUpdate?(nil)
    }
    synchronizePendingTerminalFocus(selectedID)
  }

  private func synchronizePendingTerminalFocus(_ selectedID: UUID?) {
    if let pane = pendingTerminalFocus, pane.tab != selectedID {
      pendingTerminalFocus = nil
    }
    applyPendingTerminalFocus()
  }

  func suspendTerminalFocus() {
    pendingTerminalFocus = nil
    if let currentSelectedID { splitContainers[currentSelectedID]?.suspendTerminalFocus() }
    window?.makeFirstResponder(nil)
  }

  func restoreTerminalFocus(_ pane: ModHost.Pane) {
    pendingTerminalFocus = pane
    DispatchQueue.main.async { [weak self] in self?.applyPendingTerminalFocus() }
  }

  private func applyPendingTerminalFocus() {
    guard let pane = pendingTerminalFocus, currentSelectedID == pane.tab,
          let container = splitContainers[pane.tab], container.focusTerminal(pane.leaf) else { return }
    container.terminalView(for: pane.leaf)?.setFocus(true)
    pendingTerminalFocus = nil
  }

  private func makeContainer(for session: TerminalSession, restored: Bool) -> SplitContainerView {
    let sc = SplitContainerView(frame: bounds)
    sc.allowsTerminalFocus = { [weak self] in self?.allowsTerminalFocus?() != false }
    sc.autoresizingMask = [.width, .height]
    if let reference = session.herdrCore {
      sc.herdrRoot = (session.id, reference)
      sc.restoringHerdrRoot = restored
      sc.onMissingRestoredTerminal = { [weak self] in self?.onLeafClose?(session.id) }
      if restored {
        sc.isHidden = true
        addSubview(sc)
      }
    }
    wireCallbacks(sc, sessionID: session.id)
    return sc
  }

  /// Rex タブの各リーフ → 接続先。リーフ ID はブロック ID の UUID（未分割で復元された
  /// 旧形式のタブではタブ ID で、その場合はフォーカス中のターミナルを開く）。
  private static func remotePanes(
    in sessions: [TerminalSession], trees: [UUID: SplitNode]
  ) -> [UUID: RemotePaneReference] {
    var panes = [UUID: RemotePaneReference]()
    for session in sessions {
      guard let remote = session.remote else { continue }
      for leaf in trees[session.id]?.allLeafIDs ?? [session.id] {
        panes[leaf] = RemotePaneReference(
          sessionID: remote.sessionID,
          blockID: leaf == session.id ? nil : RexLeafID.block(forLeaf: leaf),
          label: remote.label
        )
      }
    }
    return panes
  }

  /// 全リーフの作業ディレクトリを取得する。
  func allWorkingDirectories() -> [UUID: String] {
    var result: [UUID: String] = [:]
    for (_, sc) in splitContainers {
      for (leafID, view) in sc.leafTerminalViews() {
        if let cwd = view.currentWorkingDirectory {
          result[leafID] = cwd
        }
      }
    }
    return result
  }

  func updateScrollbarVisibility(_ show: Bool) {
    for (_, sc) in splitContainers {
      sc.updateScrollbarVisibility(show)
    }
  }

  func teardownAll() {
    for (_, sc) in splitContainers {
      sc.teardownAll()
      sc.removeFromSuperview()
    }
    splitContainers.removeAll()
  }

  func detachView(for sessionID: UUID) -> TerminalView? {
    guard let sc = splitContainers[sessionID] else { return nil }
    detachedIDs.insert(sessionID)
    let view = sc.detachView(for: sessionID)
    sc.teardownAll()
    sc.removeFromSuperview()
    splitContainers.removeValue(forKey: sessionID)
    return view
  }
}

extension TerminalContainerView {
  private func wireCallbacks(_ sc: SplitContainerView, sessionID: UUID) {
    sc.onSessionClose = { [weak self] leafID in
      self?.onLeafClose?(leafID)
    }
    sc.onTitleUpdate = { [weak self] title, leafID in
      self?.onTitleUpdate?(title, leafID)
    }
    sc.onHoverUrlUpdate = { [weak self] url in
      self?.onHoverUrlUpdate?(url)
    }
    sc.onBell = { [weak self] leafID in
      self?.onBell?(leafID)
    }
    sc.onNewSplit = { [weak self] leafID, direction in
      self?.onNewSplit?(leafID, direction)
    }
    sc.onGotoSplit = { [weak self] leafID, direction in
      self?.onGotoSplit?(leafID, direction)
    }
    sc.onTreeUpdate = { [weak self] updatedTree in
      self?.onTreeUpdate?(sessionID, updatedTree)
    }
    sc.onFocusChange = { [weak self] leafID in
      self?.onFocusChange?(sessionID, leafID)
    }
    sc.onTerminalFocused = { [weak self] leafID in
      self?.onTerminalFocused?(leafID)
    }
    sc.onPwdChange = { [weak self] pwd, leafID in
      self?.onPwdChange?(pwd, leafID)
    }
    sc.onProgramStatus = { [weak self] records, leafID in
      self?.onProgramStatus?(records, leafID)
    }
    sc.onCommandFinished = { [weak self] exitCode, duration, leafID in
      self?.onCommandFinished?(exitCode, duration, leafID)
    }
    sc.onDesktopNotification = { [weak self] title, body, leafID in
      self?.onDesktopNotification?(title, body, leafID)
    }
  }
}
