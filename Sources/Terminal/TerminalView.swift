import AppKit
import GhosttyKit
import QuartzCore

/// libghostty ベースのターミナルエミュレータビュー。
///
/// `CAMetalLayer` をバッキングレイヤーとして使用し、libghostty のサーフェスに
/// キーボード・マウス・ライフサイクルイベントを転送する。
/// ターミナル内検索バー機能も内蔵している。
///
/// ビューの破棄前に必ず ``teardown()`` を呼び出すこと。
public class TerminalView: NSView {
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

  lazy var searchController = SearchController(terminalView: self)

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
    searchController.teardown()

    surfaceLock.lock()
    guard let surface else {
      surfaceLock.unlock()
      return
    }
    self.surface = nil
    surfaceLock.unlock()
    ghostty_surface_free(surface)
    Unmanaged.passUnretained(self).release()
  }

  // MARK: - Layer

  override public func makeBackingLayer() -> CALayer {
    CAMetalLayer()
  }

  // MARK: - Lifecycle

  override public func viewDidMoveToWindow() {
    super.viewDidMoveToWindow()
    guard window != nil, surface == nil else { return }
    DispatchQueue.main.async { [weak self] in
      guard let self, window != nil, surface == nil else { return }
      createSurface()
    }
  }

  override public func setFrameSize(_ newSize: NSSize) {
    super.setFrameSize(newSize)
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
    if result, let surface {
      ghostty_surface_set_focus(surface, true)
    }
    return result
  }

  override public func resignFirstResponder() -> Bool {
    let result = super.resignFirstResponder()
    if result, let surface {
      ghostty_surface_set_focus(surface, false)
    }
    return result
  }

  /// サーフェスのオクルージョン状態を libghostty に通知する。
  public func setOccluded(_ occluded: Bool) {
    guard let surface else { return }
    ghostty_surface_set_occlusion(surface, occluded)
  }

  // MARK: - Cursor

  override public func resetCursorRects() {
    addCursorRect(bounds, cursor: currentCursor)
  }

  // MARK: - Rendering

  /// libghostty のサーフェスを描画する。レンダーコールバックから呼び出される。
  nonisolated func render() {
    surfaceLock.lock()
    guard let surface else {
      surfaceLock.unlock()
      return
    }
    surfaceLock.unlock()
    ghostty_surface_draw(surface)
  }

  // MARK: - Private

  private func createSurface() {
    guard let app = GhosttyApp.shared.app, let window else { return }
    guard bounds.width > 0, bounds.height > 0 else { return }

    let retainedSelf = Unmanaged.passRetained(self)
    let ptr = retainedSelf.toOpaque()

    var config = ghostty_surface_config_new()
    config.platform_tag = GHOSTTY_PLATFORM_MACOS
    config.platform.macos = ghostty_platform_macos_s(nsview: ptr)
    config.userdata = ptr
    config.scale_factor = window.backingScaleFactor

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
      ghostty_surface_set_focus(newSurface, window.isKeyWindow)
    } else {
      retainedSelf.release()
    }
  }
}
