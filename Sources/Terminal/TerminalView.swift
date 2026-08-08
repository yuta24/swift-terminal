import AppKit
import Darwin
import GhosttyKit
import QuartzCore

/// libghostty ベースのターミナルエミュレータビュー。
///
/// `CAMetalLayer` をバッキングレイヤーとして使用し、libghostty のサーフェスに
/// キーボード・マウス・ライフサイクルイベントを転送する。
/// ターミナル内検索バー機能も内蔵している。
///
/// ビューの破棄前に必ず ``teardown()`` を呼び出すこと。
public class TerminalView: NSView { // swiftlint:disable:this type_body_length
  /// libghostty のサーフェスハンドル。
  nonisolated(unsafe) var surface: ghostty_surface_t?
  /// surface アクセスを保護するロック（render と teardown の競合を防ぐ）。
  let surfaceLock = NSLock()
  /// サーフェスが閉じられたときに呼ばれるコールバック。
  nonisolated(unsafe) public var onClose: (() -> Void)?
  /// ターミナルのタイトルが変更されたときに呼ばれるコールバック。
  nonisolated(unsafe) public var onTitleChange: ((String) -> Void)?

  /// ホバー中の URL が変更されたときに呼ばれるコールバック。
  nonisolated(unsafe) public var onHoverUrlChange: ((String?) -> Void)?
  /// ターミナルベルが鳴ったときに呼ばれるコールバック。
  nonisolated(unsafe) public var onBell: (() -> Void)?
  /// 新しいスプリットが要求されたときのコールバック。
  nonisolated(unsafe) public var onNewSplit:
    ((ghostty_action_split_direction_e) -> Void)?
  /// スプリットフォーカス移動が要求されたときのコールバック。
  nonisolated(unsafe) public var onGotoSplit:
    ((ghostty_action_goto_split_e) -> Void)?
  /// 作業ディレクトリが変更されたときに呼ばれるコールバック（OSC 7）。
  nonisolated(unsafe) public var onPwdChange: ((String) -> Void)?
  /// コマンドが完了したときに呼ばれるコールバック（OSC 133）。
  nonisolated(unsafe) public var onCommandFinished:
    ((Int16, UInt64) -> Void)?
  /// デスクトップ通知が要求されたときに呼ばれるコールバック（OSC 9 / OSC 777）。
  nonisolated(unsafe) public var onDesktopNotification:
    ((String, String) -> Void)?
  /// ビューが first responder になったときのコールバック。
  nonisolated(unsafe) public var onBecomeFirstResponder: (() -> Void)?
  /// libghostty の設定が変更されたときに呼ばれるコールバック。
  nonisolated(unsafe) public var onConfigChange: (() -> Void)?
  /// スクロールバー状態が更新されたときに呼ばれるコールバック (行単位)。
  nonisolated(unsafe) public var onScrollbarUpdate:
    ((UInt64, UInt64, UInt64) -> Void)?
  /// セルサイズが変更されたときに呼ばれるコールバック (バッキングピクセル単位)。
  nonisolated(unsafe) public var onCellSizeChange: ((UInt32, UInt32) -> Void)?
  /// 子プロセスが終了し UI 通知が必要なときに呼ばれるコールバック。
  nonisolated(unsafe) public var onChildExited: ((UInt32, UInt64) -> Void)?
  /// サーフェス作成時に使用する初期作業ディレクトリ。
  public var initialWorkingDirectory: String?

  /// 子プロセスが終了し「任意のキーでクローズ」待ちの状態かどうか。
  public var isChildExited: Bool {
    childExited
  }

  /// フォアグラウンドプロセスの作業ディレクトリを返す。
  /// `proc_pidinfo` を使用して PID から CWD を取得する。
  public var currentWorkingDirectory: String? {
    guard let surface else { return nil }
    let pid = ghostty_surface_foreground_pid(surface)
    guard pid > 0 else { return nil }
    var pathInfo = proc_vnodepathinfo()
    let expectedSize = Int32(MemoryLayout<proc_vnodepathinfo>.size)
    let ret = proc_pidinfo(Int32(pid), PROC_PIDVNODEPATHINFO, 0, &pathInfo, expectedSize)
    guard ret == expectedSize else { return nil }
    return withUnsafePointer(to: &pathInfo.pvi_cdir.vip_path) {
      $0.withMemoryRebound(to: CChar.self, capacity: Int(MAXPATHLEN)) {
        String(cString: $0)
      }
    }
  }

  lazy var searchController = SearchController(terminalView: self)

  /// ウィンドウのキー・可視状態変化を監視するオブザーバー。
  private var windowObservers: [any NSObjectProtocol] = []
  /// タブ管理上、この surface が表示対象かどうか。
  private var isTabVisible = true
  /// AppKit window が画面上で visible とみなされるかどうか。
  private var isWindowVisible = false
  /// タブ管理上、この surface に focus を与えたいかどうか。
  private var wantsSurfaceFocus = false
  /// teardown 後に遅延 lifecycle callback から surface が再作成されるのを防ぐ。
  private var isTornDown = false
  /// ``isChildExited`` のバッキングストア。
  private var childExited = false

  /// 現在のマウスカーソル形状。
  var currentCursor: NSCursor = .iBeam

  /// IME の未確定テキスト（marked text）。
  var markedTextStorage: NSMutableAttributedString = .init()
  /// IME の選択範囲。
  var markedSelectedRange: NSRange = .init(location: NSNotFound, length: 0)
  /// keyDown で処理中のイベントを保持する。
  var currentKeyEvent: NSEvent?
  /// interpretKeyEvents 中に insertText で蓄積されたテキスト。
  /// nil でなければ keyDown 処理中であることを示す。
  var keyTextAccumulator: [String]?

  override public var isFlipped: Bool {
    true
  }

  override public var acceptsFirstResponder: Bool {
    true
  }

  override public init(frame frameRect: NSRect) {
    super.init(frame: frameRect)
    wantsLayer = true
    layerContentsRedrawPolicy = .duringViewResize
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) {
    fatalError()
  }

  deinit {
    assert(surface == nil, "teardown() must be called before deallocation")
  }

  /// サーフェスを解放し、検索バーを除去する。
  ///
  /// `deinit` 前に必ず呼び出すこと。呼び出さない場合はアサーションが発生する。
  public func teardown() {
    isTornDown = true
    removeWindowObservers()
    searchController.teardown()

    surfaceLock.lock()
    guard let surface else {
      surfaceLock.unlock()
      return
    }
    self.surface = nil
    ghostty_surface_free(surface)
    surfaceLock.unlock()
    Unmanaged.passUnretained(self).release()
  }

  // MARK: - Layer

  override public func makeBackingLayer() -> CALayer {
    CAMetalLayer()
  }

  // MARK: - Lifecycle

  override public func viewDidMoveToWindow() {
    super.viewDidMoveToWindow()
    guard !isTornDown else { return }
    removeWindowObservers()

    guard let window else {
      isWindowVisible = false
      applyVisibility()
      applyResolvedFocus()
      return
    }

    isWindowVisible = window.occlusionState.contains(.visible)
    addWindowObservers(for: window)

    guard surface == nil else {
      applyVisibility()
      applyResolvedFocus()
      return
    }

    DispatchQueue.main.async { [weak self] in
      guard let self, self.window != nil, surface == nil else { return }
      createSurface()
    }
  }

  override public func setFrameSize(_ newSize: NSSize) {
    super.setFrameSize(newSize)
    guard !isTornDown else { return }
    if surface == nil, window != nil, newSize.width > 0, newSize.height > 0 {
      createSurface()
      return
    }
    guard let surface else { return }
    let scale = window?.backingScaleFactor ?? 2.0
    ghostty_surface_set_size(surface, UInt32(newSize.width * scale), UInt32(newSize.height * scale))
  }

  override public func viewDidChangeBackingProperties() {
    super.viewDidChangeBackingProperties()
    guard let surface, let window else { return }
    let scale = window.backingScaleFactor
    (layer as? CAMetalLayer)?.contentsScale = scale
    ghostty_surface_set_content_scale(surface, scale, scale)
  }

  override public func becomeFirstResponder() -> Bool {
    let result = super.becomeFirstResponder()
    if result {
      applyResolvedFocus()
      onBecomeFirstResponder?()
    }
    return result
  }

  override public func resignFirstResponder() -> Bool {
    let result = super.resignFirstResponder()
    if result {
      applyResolvedFocus()
    }
    return result
  }

  /// サーフェスのオクルージョン状態を libghostty に通知する。
  public func setOccluded(_ occluded: Bool) {
    isTabVisible = !occluded
    applyVisibility()
    applyResolvedFocus()
  }

  /// サーフェスのフォーカス状態を libghostty に通知する。
  public func setFocus(_ focused: Bool) {
    wantsSurfaceFocus = focused
    applyResolvedFocus()
  }

  /// 子プロセスの終了を記録し、``onChildExited`` で UI に通知する。
  ///
  /// ウィンドウに載っていない（破棄途中の）ビューでは通知しない。
  func handleChildExited(exitCode: UInt32, runtimeMs: UInt64) {
    guard window != nil, !childExited else { return }
    childExited = true
    onChildExited?(exitCode, runtimeMs)
  }

  // MARK: - Private

  private func createSurface() {
    guard !isTornDown else { return }
    guard let app = GhosttyApp.shared.app, let window else { return }
    guard bounds.width > 0, bounds.height > 0 else { return }

    let retainedSelf = Unmanaged.passRetained(self)
    let ptr = retainedSelf.toOpaque()

    var config = ghostty_surface_config_new()
    config.platform_tag = GHOSTTY_PLATFORM_MACOS
    config.platform.macos = ghostty_platform_macos_s(nsview: ptr)
    config.userdata = ptr
    config.scale_factor = window.backingScaleFactor

    let cwdCString = initialWorkingDirectory.flatMap { strdup($0) }
    defer { cwdCString.map { free($0) } }
    config.working_directory = UnsafePointer(cwdCString)

    let newSurface = ghostty_surface_new(app, &config)
    if let newSurface {
      surface = newSurface

      let scale = window.backingScaleFactor
      (layer as? CAMetalLayer)?.contentsScale = scale
      ghostty_surface_set_content_scale(newSurface, scale, scale)
      ghostty_surface_set_size(
        newSurface,
        UInt32(bounds.width * scale),
        UInt32(bounds.height * scale)
      )
      isWindowVisible = window.occlusionState.contains(.visible)
      applyVisibility()
      applyResolvedFocus()
    } else {
      retainedSelf.release()
    }
  }

  private func addWindowObservers(for window: NSWindow) {
    let names: [Notification.Name] = [
      NSWindow.didBecomeKeyNotification,
      NSWindow.didResignKeyNotification,
      NSWindow.didChangeOcclusionStateNotification
    ]

    for name in names {
      let notificationName = name
      windowObservers.append(
        NotificationCenter.default.addObserver(
          forName: notificationName, object: window, queue: .main
        ) { [weak self] _ in
          MainActor.assumeIsolated {
            guard let self else { return }
            if notificationName == NSWindow.didChangeOcclusionStateNotification {
              self.isWindowVisible = self.window?.occlusionState.contains(.visible) ?? false
              self.applyVisibility()
            }
            self.applyResolvedFocus()
          }
        }
      )
    }
  }

  private func removeWindowObservers() {
    for observer in windowObservers {
      NotificationCenter.default.removeObserver(observer)
    }
    windowObservers.removeAll()
  }

  private func applyVisibility() {
    guard let surface else { return }
    ghostty_surface_set_occlusion(surface, isTabVisible && isWindowVisible)
  }

  private func applyResolvedFocus() {
    guard let surface else { return }
    let focused = wantsSurfaceFocus
      && isTabVisible
      && isWindowVisible
      && window?.isKeyWindow == true
      && window?.firstResponder === self
    ghostty_surface_set_focus(surface, focused)
  }
}
