import AppKit
import Terminal
import TerminalSession

/// ``SplitNode`` ツリーに基づいてペインをレイアウトする NSView。
///
/// リーフノードは ``TerminalView`` を配置し、スプリットノードでは
/// 再帰的にサブビューを分割する。ディバイダーのドラッグリサイズに対応。
class SplitContainerView: NSView { // swiftlint:disable:this type_body_length
  override var isFlipped: Bool {
    true
  }

  private var currentNode: SplitNode?
  private var scrollableViews: [UUID: ScrollableTerminalView] = [:]
  private var dividers: [DividerView] = []
  private var focusedLeafID: UUID?
  private var focusBorderView: FocusBorderView?
  var showsScrollbar: Bool = true
  var herdrRoot: (id: UUID, reference: HerdrCoreReference)?
  var restoringHerdrRoot = false
  var onMissingRestoredTerminal: (() -> Void)?
  /// Rex ブロックを表示するリーフ。新規作成時のみ参照する。
  var remotePanes: [UUID: RemotePaneReference] = [:]
  /// Rex タブでズーム中のリーフ。レイアウトはそのままに、そのペインだけを全面に描く。
  var zoomedLeafID: UUID?
  /// Rex タブのディバイダー操作。設定されている間はローカルのツリーを変えず、サーバーへ送る。
  var onRemoteRatio: ((SplitNode.Split, CGFloat) -> Void)?

  var onSessionClose: ((UUID) -> Void)?
  var onTitleUpdate: ((String, UUID) -> Void)?
  var onHoverUrlUpdate: ((String?) -> Void)?
  var onBell: ((UUID) -> Void)?
  var onNewSplit: ((UUID, ghostty_action_split_direction_e) -> Void)?
  var onGotoSplit: ((UUID, ghostty_action_goto_split_e) -> Void)?
  var onTreeUpdate: ((SplitNode) -> Void)?
  var allowsTerminalFocus: (() -> Bool)?
  var onFocusChange: ((UUID) -> Void)?
  var onTerminalFocused: ((UUID) -> Void)?
  var onPwdChange: ((String, UUID) -> Void)?
  var onProgramStatus: ((ProgramStatusRecords, UUID) -> Void)?
  var onCommandFinished: ((Int16, UInt64, UUID) -> Void)?
  var onDesktopNotification: ((String, String, UUID) -> Void)?
  /// プログラム的な makeFirstResponder による再帰的なフォーカス更新を防ぐフラグ。
  private var isApplyingFocus = false

  // MARK: - Public API

  func update(
    node: SplitNode?,
    focusedID: UUID?,
    consumePending: ((UUID) -> TerminalView?)? = nil,
    workingDirectories: [UUID: String] = [:]
  ) {
    let oldNode = currentNode
    currentNode = node
    focusedLeafID = focusedID

    guard let node else {
      teardownAll()
      return
    }

    let neededIDs = Set(node.allLeafIDs)
    let existingIDs = Set(scrollableViews.keys)

    for id in existingIDs.subtracting(neededIDs) {
      scrollableViews[id]?.teardown()
      scrollableViews[id]?.removeFromSuperview()
      scrollableViews.removeValue(forKey: id)
    }

    for id in neededIDs.subtracting(existingIDs) {
      if let pending = consumePending?(id) {
        adoptView(pending, for: id)
      } else {
        createTerminalView(for: id, workingDirectory: workingDirectories[id], remote: remotePanes[id])
      }
    }

    relayout()
    updateFocus(focusedID)
  }

  func teardownAll() {
    for (_, view) in scrollableViews {
      view.teardown()
      view.removeFromSuperview()
    }
    scrollableViews.removeAll()
    for d in dividers {
      d.removeFromSuperview()
    }
    dividers.removeAll()
    focusBorderView?.removeFromSuperview()
    focusBorderView = nil
  }

  func detachView(for id: UUID) -> TerminalView? {
    guard let scrollable = scrollableViews.removeValue(forKey: id) else { return nil }
    let tv = scrollable.terminalView
    scrollable.detachTerminalView()
    tv.setOccluded(true)
    scrollable.removeFromSuperview()
    return tv
  }

  func terminalView(for id: UUID) -> TerminalView? {
    scrollableViews[id]?.terminalView
  }

  /// 全リーフのターミナルビューを返す。
  func leafTerminalViews() -> [UUID: TerminalView] {
    scrollableViews.mapValues { $0.terminalView }
  }

  // MARK: - Layout

  private func layoutNode(_ node: SplitNode, in rect: NSRect) {
    switch node {
    case let .leaf(id):
      guard let view = scrollableViews[id] else { return }
      view.frame = rect
      if view.superview !== self {
        addSubview(view)
      }

    case let .split(s):
      let (leftRect, rightRect) = splitRects(
        rect, direction: s.direction, ratio: s.ratio
      )
      layoutNode(s.left, in: leftRect)
      layoutNode(s.right, in: rightRect)
      addDivider(in: rect, direction: s.direction, ratio: s.ratio, split: s)
    }
  }

  private func splitRects(
    _ rect: NSRect,
    direction: SplitNode.Direction,
    ratio: CGFloat
  ) -> (NSRect, NSRect) {
    let dividerSize: CGFloat = 1
    switch direction {
    case .horizontal:
      let leftWidth = (rect.width - dividerSize) * ratio
      let left = NSRect(
        x: rect.minX, y: rect.minY,
        width: leftWidth, height: rect.height
      )
      let right = NSRect(
        x: rect.minX + leftWidth + dividerSize, y: rect.minY,
        width: rect.width - leftWidth - dividerSize, height: rect.height
      )
      return (left, right)
    case .vertical:
      let topHeight = (rect.height - dividerSize) * ratio
      let top = NSRect(
        x: rect.minX, y: rect.minY,
        width: rect.width, height: topHeight
      )
      let bottom = NSRect(
        x: rect.minX, y: rect.minY + topHeight + dividerSize,
        width: rect.width, height: rect.height - topHeight - dividerSize
      )
      return (top, bottom)
    }
  }

  override func resizeSubviews(withOldSize oldSize: NSSize) {
    super.resizeSubviews(withOldSize: oldSize)
    relayout()
    refreshFocusBorder()
  }

  /// Draws the tree, or only the zoomed pane (Rex) over the whole area.
  private func relayout() {
    for d in dividers {
      d.removeFromSuperview()
    }
    dividers.removeAll()
    guard let node = currentNode else { return }
    if let zoomed = zoomedLeafID, let view = scrollableViews[zoomed] {
      for (id, other) in scrollableViews {
        other.isHidden = id != zoomed
      }
      view.frame = bounds
      if view.superview !== self { addSubview(view) }
      return
    }
    for view in scrollableViews.values {
      view.isHidden = false
    }
    layoutNode(node, in: bounds)
  }

  // MARK: - Dividers

  private func addDivider(
    in rect: NSRect,
    direction: SplitNode.Direction,
    ratio: CGFloat,
    split: SplitNode.Split
  ) {
    let dividerSize: CGFloat = 1
    let hitboxPadding: CGFloat = 3

    let frame: NSRect
    switch direction {
    case .horizontal:
      let x = rect.minX + (rect.width - dividerSize) * ratio
      frame = NSRect(
        x: x - hitboxPadding, y: rect.minY,
        width: dividerSize + hitboxPadding * 2, height: rect.height
      )
    case .vertical:
      let y = rect.minY + (rect.height - dividerSize) * ratio
      frame = NSRect(
        x: rect.minX, y: y - hitboxPadding,
        width: rect.width, height: dividerSize + hitboxPadding * 2
      )
    }

    let divider = DividerView(frame: frame)
    divider.direction = direction
    divider.containingRect = rect
    divider.onRatioChange = { [weak self] newRatio in
      self?.handleRatioChange(newRatio, split: split)
    }
    addSubview(divider)
    dividers.append(divider)
  }

  private func handleRatioChange(_ newRatio: CGFloat, split: SplitNode.Split) {
    if let onRemoteRatio {
      onRemoteRatio(split, newRatio)
      return
    }
    guard var node = currentNode else { return }
    let leftIDs = split.left.allLeafIDs
    if let firstID = leftIDs.first {
      node.updateRatio(newRatio, forSplitWithLeftContaining: firstID)
      currentNode = node
      for d in dividers {
        d.removeFromSuperview()
      }
      dividers.removeAll()
      layoutNode(node, in: bounds)
      refreshFocusBorder()
      onTreeUpdate?(node)
    }
  }

  // MARK: - Focus

  private func updateFocus(_ focusedID: UUID?) {
    let hasSplits = scrollableViews.count > 1
    let allowsFocus = allowsTerminalFocus?() != false
    var focusedFrame: NSRect?
    for (id, scrollable) in scrollableViews {
      let tv = scrollable.terminalView
      let isFocused = id == focusedID
      tv.setOccluded(false)
      tv.setFocus(isFocused && allowsFocus)
      if hasSplits, isFocused {
        focusedFrame = scrollable.frame
      }
      if isFocused {
        DispatchQueue.main.async { [weak self] in
          guard let self, focusedLeafID == id else { return }
          _ = focusTerminal(id)
        }
      }
    }
    updateFocusBorder(frame: focusedFrame)
  }

  func suspendTerminalFocus() {
    if let focusedLeafID { terminalView(for: focusedLeafID)?.setFocus(false) }
  }

  func focusTerminal(_ id: UUID) -> Bool {
    guard !isHidden, allowsTerminalFocus?() != false, let window,
          let terminal = terminalView(for: id), terminal.window === window else { return false }
    isApplyingFocus = true
    defer { isApplyingFocus = false }
    return window.makeFirstResponder(terminal)
  }
}

// MARK: - View Creation

extension SplitContainerView {
  func refreshFocusBorder() {
    guard scrollableViews.count > 1,
          let focusedID = focusedLeafID,
          let view = scrollableViews[focusedID] else {
      updateFocusBorder(frame: nil)
      return
    }
    updateFocusBorder(frame: view.frame)
  }

  func updateFocusBorder(frame: NSRect?) {
    guard let frame else {
      focusBorderView?.removeFromSuperview()
      focusBorderView = nil
      return
    }
    if focusBorderView == nil {
      focusBorderView = FocusBorderView()
    }
    guard let border = focusBorderView else { return }
    border.frame = frame
    border.needsDisplay = true
    if border.superview !== self {
      addSubview(border)
    }
    addSubview(border, positioned: .above, relativeTo: nil)
  }

  func setAllOccluded(_ occluded: Bool) {
    for (_, scrollable) in scrollableViews {
      scrollable.terminalView.setOccluded(occluded)
      if occluded { scrollable.terminalView.setFocus(false) }
    }
  }

  func updateScrollbarVisibility(_ show: Bool) {
    showsScrollbar = show
    for (_, scrollable) in scrollableViews {
      scrollable.showsScrollbar = show
    }
  }

  func createTerminalView(for id: UUID, workingDirectory: String? = nil, remote: RemotePaneReference? = nil) {
    let scrollable = ScrollableTerminalView(frame: bounds)
    scrollable.autoresizingMask = []
    scrollable.showsScrollbar = showsScrollbar
    scrollable.terminalView.initialWorkingDirectory = workingDirectory
    scrollable.terminalView.remotePane = remote
    if let herdrRoot, herdrRoot.id == id {
      scrollable.terminalView.herdrCore = herdrRoot.reference
      if restoringHerdrRoot { scrollable.terminalView.onMissingRestoredTerminal = onMissingRestoredTerminal }
    }
    wireCallbacks(scrollable.terminalView, for: id)
    scrollableViews[id] = scrollable
  }

  func adoptView(_ view: TerminalView, for id: UUID) {
    if view.onMissingRestoredTerminal != nil { view.onMissingRestoredTerminal = onMissingRestoredTerminal }
    let scrollable = ScrollableTerminalView(frame: bounds, wrapping: view)
    scrollable.autoresizingMask = []
    scrollable.showsScrollbar = showsScrollbar
    wireCallbacks(view, for: id)
    scrollableViews[id] = scrollable
  }

  func wireCallbacks(_ view: TerminalView, for id: UUID) {
    let leafID = id
    view.onClose = { [weak self] in
      self?.onSessionClose?(leafID)
    }
    view.onTitleChange = { [weak self] title in
      self?.onTitleUpdate?(title, leafID)
    }
    view.onHoverUrlChange = { [weak self] url in
      self?.onHoverUrlUpdate?(url)
    }
    view.onBell = { [weak self] in
      self?.onBell?(leafID)
    }
    view.onNewSplit = { [weak self] direction in
      self?.onNewSplit?(leafID, direction)
    }
    view.onGotoSplit = { [weak self] direction in
      self?.onGotoSplit?(leafID, direction)
    }
    view.onPwdChange = { [weak self] pwd in
      self?.onPwdChange?(pwd, leafID)
    }
    view.onProgramStatus = { [weak self] records in
      self?.onProgramStatus?(records, leafID)
    }
    view.onCommandFinished = { [weak self] exitCode, duration in
      self?.onCommandFinished?(exitCode, duration, leafID)
    }
    view.onDesktopNotification = { [weak self] title, body in
      self?.onDesktopNotification?(title, body, leafID)
    }
    view.onBecomeFirstResponder = { [weak self] in
      guard let self, !self.isApplyingFocus else { return }
      onFocusChange?(leafID)
    }
    view.onGainKeyFocus = { [weak self] in
      self?.onTerminalFocused?(leafID)
    }
  }
}

// MARK: - Focus Border View

private class FocusBorderView: NSView {
  private let borderWidth: CGFloat = 1

  override init(frame: NSRect) {
    super.init(frame: frame)
    wantsLayer = true
    layer?.zPosition = 100
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) {
    fatalError()
  }

  override var isFlipped: Bool {
    true
  }

  override func hitTest(_ point: NSPoint) -> NSView? {
    nil
  }

  override func draw(_ dirtyRect: NSRect) {
    NSColor.controlAccentColor.setStroke()
    let path = NSBezierPath(rect: bounds.insetBy(dx: borderWidth / 2, dy: borderWidth / 2))
    path.lineWidth = borderWidth
    path.stroke()
  }
}

// MARK: - Divider View

private class DividerView: NSView {
  var direction: SplitNode.Direction = .horizontal
  var containingRect: NSRect = .zero
  var onRatioChange: ((CGFloat) -> Void)?

  override func draw(_ dirtyRect: NSRect) {
    NSColor.separatorColor.setFill()
    let line: NSRect
    switch direction {
    case .horizontal:
      let x = bounds.width / 2
      line = NSRect(x: x - 0.5, y: 0, width: 1, height: bounds.height)
    case .vertical:
      let y = bounds.height / 2
      line = NSRect(x: 0, y: y - 0.5, width: bounds.width, height: 1)
    }
    line.fill()
  }

  override func resetCursorRects() {
    let cursor: NSCursor = direction == .horizontal
      ? .resizeLeftRight : .resizeUpDown
    addCursorRect(bounds, cursor: cursor)
  }

  override func mouseDragged(with event: NSEvent) {
    let location = superview?.convert(event.locationInWindow, from: nil) ?? .zero
    let minRatio: CGFloat = 0.1
    let maxRatio: CGFloat = 0.9

    let ratio: CGFloat = switch direction {
    case .horizontal:
      ((location.x - containingRect.minX) / containingRect.width)
        .clamped(to: minRatio ... maxRatio)
    case .vertical:
      ((location.y - containingRect.minY) / containingRect.height)
        .clamped(to: minRatio ... maxRatio)
    }
    onRatioChange?(ratio)
  }
}

extension CGFloat {
  fileprivate func clamped(to range: ClosedRange<CGFloat>) -> CGFloat {
    Swift.min(Swift.max(self, range.lowerBound), range.upperBound)
  }
}
