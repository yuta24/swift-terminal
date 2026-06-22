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
public class TerminalView: NSView { // swiftlint:disable:this type_body_length
  /// libghostty のサーフェスハンドル。
  nonisolated(unsafe) var surface: ghostty_surface_t?
  /// surface アクセスを保護するロック（render と teardown の競合を防ぐ）。
  let surfaceLock = NSLock()
  /// サーフェスが閉じられたときに呼ばれるコールバック。
  nonisolated(unsafe) public var onClose: (() -> Void)?
  /// ターミナルのタイトルが変更されたときに呼ばれるコールバック。
  nonisolated(unsafe) public var onTitleChange: ((String) -> Void)?

  private var searchBar: SearchBarView?
  private var searchTotal: Int?
  private var searchSelected: Int?

  /// IME の未確定テキスト（marked text）。
  var markedTextStorage: NSMutableAttributedString = .init()
  /// IME の選択範囲。
  var markedSelectedRange: NSRange = .init(location: NSNotFound, length: 0)
  /// keyDown で処理中のイベントを保持する。
  var currentKeyEvent: NSEvent?
  /// interpretKeyEvents のコールバックで処理されたかを追跡する。
  var keyEventHandled = false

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
    searchBar?.removeFromSuperview()
    searchBar = nil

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
    createSurface()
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
  /// - Parameter occluded: ビューが遮蔽されている場合は `true`。
  public func setOccluded(_ occluded: Bool) {
    guard let surface else { return }
    ghostty_surface_set_occlusion(surface, occluded)
  }

  // MARK: - Keyboard

  override public func keyDown(with event: NSEvent) {
    guard let surface else {
      super.keyDown(with: event)
      return
    }

    let key = translateKeyCode(event.keyCode)
    let mods = translateModifiers(event.modifierFlags)
    let translationMods = ghostty_surface_key_translation_mods(surface, mods)

    // IME 変換中でなければバインディングを先にチェックする
    if key != GHOSTTY_KEY_UNIDENTIFIED, markedTextStorage.length == 0 {
      var input = ghostty_input_key_s()
      input.action = event.isARepeat ? GHOSTTY_ACTION_REPEAT : GHOSTTY_ACTION_PRESS
      input.mods = translationMods
      input.consumed_mods = GHOSTTY_MODS_NONE
      input.keycode = UInt32(key.rawValue)
      input.composing = false

      var flags = GHOSTTY_BINDING_FLAGS_CONSUMED
      if ghostty_surface_key_is_binding(surface, input, &flags) {
        _ = ghostty_surface_key(surface, input)
        return
      }
    }

    // IME / テキスト入力システムに委譲する
    currentKeyEvent = event
    keyEventHandled = false
    interpretKeyEvents([event])

    if !keyEventHandled {
      let text = event.characters ?? ""
      let unshifted = event.charactersIgnoringModifiers?.unicodeScalars.first
        .map { UInt32($0.value) } ?? 0

      text.withCString { cstr in
        var input = ghostty_input_key_s()
        input.action = event.isARepeat ? GHOSTTY_ACTION_REPEAT : GHOSTTY_ACTION_PRESS
        input.mods = translationMods
        input.consumed_mods = GHOSTTY_MODS_NONE
        input.keycode = UInt32(key.rawValue)
        input.text = cstr
        input.unshifted_codepoint = unshifted
        input.composing = false
        _ = ghostty_surface_key(surface, input)
      }
    }

    currentKeyEvent = nil
  }

  override public func keyUp(with event: NSEvent) {
    let key = translateKeyCode(event.keyCode)
    guard let surface, key != GHOSTTY_KEY_UNIDENTIFIED else { return }

    var input = ghostty_input_key_s()
    input.action = GHOSTTY_ACTION_RELEASE
    input.mods = translateModifiers(event.modifierFlags)
    input.consumed_mods = GHOSTTY_MODS_NONE
    input.keycode = UInt32(key.rawValue)
    _ = ghostty_surface_key(surface, input)
  }

  override public func flagsChanged(with event: NSEvent) {
    let key = translateKeyCode(event.keyCode)
    guard let surface, key != GHOSTTY_KEY_UNIDENTIFIED else { return }

    let flags = event.modifierFlags
    let pressed: Bool
    switch event.keyCode {
    case 0x38, 0x3C: pressed = flags.contains(.shift)
    case 0x3B, 0x3E: pressed = flags.contains(.control)
    case 0x3A, 0x3D: pressed = flags.contains(.option)
    case 0x37, 0x36: pressed = flags.contains(.command)
    case 0x39: pressed = flags.contains(.capsLock)
    default: return
    }

    var input = ghostty_input_key_s()
    input.action = pressed ? GHOSTTY_ACTION_PRESS : GHOSTTY_ACTION_RELEASE
    input.mods = translateModifiers(flags)
    input.consumed_mods = GHOSTTY_MODS_NONE
    input.keycode = UInt32(key.rawValue)
    _ = ghostty_surface_key(surface, input)
  }

  // MARK: - Mouse

  override public func updateTrackingAreas() {
    super.updateTrackingAreas()
    for area in trackingAreas {
      removeTrackingArea(area)
    }
    addTrackingArea(NSTrackingArea(
      rect: bounds,
      options: [.mouseMoved, .mouseEnteredAndExited, .activeInKeyWindow, .inVisibleRect],
      owner: self
    ))
  }

  override public func mouseDown(with event: NSEvent) {
    window?.makeFirstResponder(self)
    handleMouseButton(event, state: GHOSTTY_MOUSE_PRESS, button: GHOSTTY_MOUSE_LEFT)
  }

  override public func mouseUp(with event: NSEvent) {
    handleMouseButton(event, state: GHOSTTY_MOUSE_RELEASE, button: GHOSTTY_MOUSE_LEFT)
  }

  override public func rightMouseDown(with event: NSEvent) {
    handleMouseButton(event, state: GHOSTTY_MOUSE_PRESS, button: GHOSTTY_MOUSE_RIGHT)
  }

  override public func rightMouseUp(with event: NSEvent) {
    handleMouseButton(event, state: GHOSTTY_MOUSE_RELEASE, button: GHOSTTY_MOUSE_RIGHT)
  }

  override public func mouseMoved(with event: NSEvent) {
    updateMousePosition(event)
  }

  override public func mouseDragged(with event: NSEvent) {
    updateMousePosition(event)
  }

  override public func scrollWheel(with event: NSEvent) {
    guard let surface else { return }
    ghostty_surface_mouse_scroll(
      surface,
      event.scrollingDeltaX,
      event.scrollingDeltaY,
      event.hasPreciseScrollingDeltas ? 1 : 0
    )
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

  /// libghostty のサーフェスを生成し、Metal レイヤーに紐づける。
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
      ghostty_surface_set_focus(newSurface, window.isKeyWindow)
    } else {
      retainedSelf.release()
    }
  }

  /// マウスボタンイベントをサーフェスに転送する。
  private func handleMouseButton(
    _ event: NSEvent,
    state: ghostty_input_mouse_state_e,
    button: ghostty_input_mouse_button_e
  ) {
    guard let surface else { return }
    updateMousePosition(event)
    let mods = translateModifiers(event.modifierFlags)
    _ = ghostty_surface_mouse_button(surface, state, button, mods)
  }

  /// マウス座標をサーフェスに通知する。
  private func updateMousePosition(_ event: NSEvent) {
    guard let surface else { return }
    let point = convert(event.locationInWindow, from: nil)
    let scale = window?.backingScaleFactor ?? 1.0
    let mods = translateModifiers(event.modifierFlags)
    ghostty_surface_mouse_pos(surface, point.x * scale, point.y * scale, mods)
  }

  // MARK: - Search

  /// 検索バーを表示する。既に表示中の場合はフォーカスを移す。
  @objc public func showSearchBar(_ sender: Any?) {
    if let searchBar {
      searchBar.focusSearchField()
      return
    }
    createSearchBar()
    sendSearchQuery("")
  }

  /// 次の検索結果にナビゲートする。
  @objc public func findNext(_ sender: Any?) {
    guard let surface, searchBar != nil else { return }
    let action = "navigate_search:next"
    ghostty_surface_binding_action(
      surface, action, UInt(action.lengthOfBytes(using: .utf8))
    )
  }

  /// 前の検索結果にナビゲートする。
  @objc public func findPrevious(_ sender: Any?) {
    guard let surface, searchBar != nil else { return }
    let action = "navigate_search:previous"
    ghostty_surface_binding_action(
      surface, action, UInt(action.lengthOfBytes(using: .utf8))
    )
  }

  /// libghostty からの検索開始アクションに応答して検索バーを表示する。
  /// - Parameter needle: 初期検索文字列。`nil` の場合は空欄で開く。
  func startSearch(needle: String?) {
    if let searchBar {
      if let needle, !needle.isEmpty {
        searchBar.needle = needle
      }
      searchBar.focusSearchField()
      return
    }
    createSearchBar(needle: needle)
  }

  /// libghostty からの検索終了アクションに応答して検索バーを閉じる。
  func endSearch() {
    dismissSearchBar()
  }

  /// 検索結果の合計件数を更新する。
  func updateSearchTotal(_ total: Int?) {
    searchTotal = total
    searchBar?.updateResults(total: searchTotal, selected: searchSelected)
  }

  /// 現在選択されている検索結果のインデックスを更新する。
  func updateSearchSelected(_ selected: Int?) {
    searchSelected = selected
    searchBar?.updateResults(total: searchTotal, selected: searchSelected)
  }

  /// 検索を終了し、サーフェスに終了を通知して検索バーを閉じる。
  private func closeSearch() {
    guard searchBar != nil else { return }
    sendEndSearch()
    dismissSearchBar()
  }

  /// 検索バーを生成してビューに追加する。
  private func createSearchBar(needle: String? = nil) {
    let bar = SearchBarView()
    bar.delegate = self
    addSubview(bar)
    NSLayoutConstraint.activate([
      bar.topAnchor.constraint(equalTo: topAnchor, constant: 8),
      bar.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -8)
    ])
    searchBar = bar
    if let needle, !needle.isEmpty {
      bar.needle = needle
    }
    bar.focusSearchField()
  }

  /// 検索バーをビューから除去し、フォーカスをターミナルに戻す。
  private func dismissSearchBar() {
    searchBar?.removeFromSuperview()
    searchBar = nil
    searchTotal = nil
    searchSelected = nil
    window?.makeFirstResponder(self)
  }

  /// 検索クエリをサーフェスに送信する。
  private func sendSearchQuery(_ query: String) {
    guard let surface else { return }
    let action = "search:\(query)"
    ghostty_surface_binding_action(
      surface, action, UInt(action.lengthOfBytes(using: .utf8))
    )
  }

  /// 検索終了コマンドをサーフェスに送信する。
  private func sendEndSearch() {
    guard let surface else { return }
    let action = "end_search"
    ghostty_surface_binding_action(
      surface, action, UInt(action.lengthOfBytes(using: .utf8))
    )
  }
}

// MARK: - SearchBarDelegate

extension TerminalView: SearchBarDelegate {
  func searchBar(_ searchBar: SearchBarView, didChangeQuery query: String) {
    sendSearchQuery(query)
  }

  func searchBarDidNavigateNext(_ searchBar: SearchBarView) {
    findNext(nil)
  }

  func searchBarDidNavigatePrevious(_ searchBar: SearchBarView) {
    findPrevious(nil)
  }

  func searchBarDidClose(_ searchBar: SearchBarView) {
    closeSearch()
  }
}
