import AppKit

/// ``TerminalView`` を `NSScrollView` で包み、ネイティブ macOS スクロールバーを提供するビュー。
///
/// スクロールホイールは libghostty が直接処理するため `NSScrollView` をバイパスし、
/// スクロールバーのサムドラッグのみ `NSScrollView` 経由で処理する。
public class ScrollableTerminalView: NSView {
  public let terminalView: TerminalView
  private let scrollView: NonScrollingScrollView
  private let documentView: NSView
  private var observers: [any NSObjectProtocol] = []

  private var cellHeight: CGFloat = 0
  private var scrollbarTotal: UInt64 = 0
  private var scrollbarOffset: UInt64 = 0
  private var scrollbarLen: UInt64 = 0
  private var isLiveScrolling = false
  private var lastSentRow: Int?

  public var showsScrollbar: Bool = true {
    didSet {
      scrollView.hasVerticalScroller = showsScrollbar
    }
  }

  override public var isFlipped: Bool {
    true
  }

  override public init(frame frameRect: NSRect) {
    let tv = TerminalView(frame: NSRect(origin: .zero, size: frameRect.size))
    tv.autoresizingMask = []
    terminalView = tv

    documentView = NSView(frame: NSRect(origin: .zero, size: frameRect.size))
    scrollView = NonScrollingScrollView(frame: NSRect(origin: .zero, size: frameRect.size))

    super.init(frame: frameRect)
    setUp()
  }

  public init(frame frameRect: NSRect, wrapping existingView: TerminalView) {
    terminalView = existingView
    terminalView.autoresizingMask = []

    documentView = NSView(frame: NSRect(origin: .zero, size: frameRect.size))
    scrollView = NonScrollingScrollView(frame: NSRect(origin: .zero, size: frameRect.size))

    super.init(frame: frameRect)
    setUp()
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) {
    fatalError()
  }

  private func setUp() {
    wantsLayer = true

    scrollView.hasVerticalScroller = true
    scrollView.hasHorizontalScroller = false
    scrollView.autohidesScrollers = false
    scrollView.scrollerStyle = .overlay
    scrollView.drawsBackground = false
    scrollView.contentView.clipsToBounds = false
    scrollView.usesPredominantAxisScrolling = true
    scrollView.documentView = documentView
    scrollView.terminalView = terminalView

    documentView.addSubview(terminalView)
    addSubview(scrollView)

    terminalView.onScrollbarUpdate = { [weak self] total, offset, len in
      self?.handleScrollbarUpdate(total: total, offset: offset, len: len)
    }
    terminalView.onCellSizeChange = { [weak self] width, height in
      self?.handleCellSizeChange(width: width, height: height)
    }

    addObservers()
  }

  private func addObservers() {
    scrollView.contentView.postsBoundsChangedNotifications = true
    observers.append(NotificationCenter.default.addObserver(
      forName: NSView.boundsDidChangeNotification,
      object: scrollView.contentView,
      queue: .main
    ) { [weak self] _ in
      MainActor.assumeIsolated { self?.synchronizeSurfaceView() }
    })

    observers.append(NotificationCenter.default.addObserver(
      forName: NSScrollView.willStartLiveScrollNotification,
      object: scrollView,
      queue: .main
    ) { [weak self] _ in
      MainActor.assumeIsolated { self?.isLiveScrolling = true }
    })

    observers.append(NotificationCenter.default.addObserver(
      forName: NSScrollView.didEndLiveScrollNotification,
      object: scrollView,
      queue: .main
    ) { [weak self] _ in
      MainActor.assumeIsolated { self?.isLiveScrolling = false }
    })

    observers.append(NotificationCenter.default.addObserver(
      forName: NSScrollView.didLiveScrollNotification,
      object: scrollView,
      queue: .main
    ) { [weak self] _ in
      MainActor.assumeIsolated { self?.handleLiveScroll() }
    })

    observers.append(NotificationCenter.default.addObserver(
      forName: NSScroller.preferredScrollerStyleDidChangeNotification,
      object: nil,
      queue: .main
    ) { [weak self] _ in
      MainActor.assumeIsolated { self?.scrollView.scrollerStyle = .overlay }
    })
  }

  /// TerminalView を破棄せずにオブザーバのみクリーンアップする。
  /// タブ転送で TerminalView を取り出す際に使用する。
  public func detachTerminalView() {
    removeObservers()
    terminalView.removeFromSuperview()
  }

  public func teardown() {
    removeObservers()
    terminalView.teardown()
  }

  private func removeObservers() {
    for observer in observers {
      NotificationCenter.default.removeObserver(observer)
    }
    observers.removeAll()
    terminalView.onScrollbarUpdate = nil
    terminalView.onCellSizeChange = nil
  }

  // MARK: - Layout

  override public func layout() {
    super.layout()
    scrollView.frame = bounds
    terminalView.frame.size = scrollView.contentSize
    documentView.frame.size.width = scrollView.contentSize.width
    synchronizeScrollView()
    synchronizeSurfaceView()
  }

  // MARK: - Scrollbar State

  private func handleScrollbarUpdate(total: UInt64, offset: UInt64, len: UInt64) {
    scrollbarTotal = total
    scrollbarOffset = offset
    scrollbarLen = len
    synchronizeScrollView()
  }

  private func handleCellSizeChange(width: UInt32, height: UInt32) {
    let scale = window?.backingScaleFactor ?? 2.0
    cellHeight = CGFloat(height) / scale
    synchronizeScrollView()
  }

  private func synchronizeScrollView() {
    documentView.frame.size.height = documentHeight()

    if !isLiveScrolling, cellHeight > 0, scrollbarTotal > 0 {
      let offsetY = CGFloat(scrollbarTotal - scrollbarOffset - scrollbarLen) * cellHeight
      scrollView.contentView.scroll(to: CGPoint(x: 0, y: offsetY))
      lastSentRow = Int(scrollbarOffset)
    }

    scrollView.reflectScrolledClipView(scrollView.contentView)
  }

  private func synchronizeSurfaceView() {
    let visibleRect = scrollView.contentView.documentVisibleRect
    terminalView.frame.origin = visibleRect.origin
  }

  private func handleLiveScroll() {
    guard cellHeight > 0 else { return }
    let visibleRect = scrollView.contentView.documentVisibleRect
    let docHeight = documentView.frame.height
    let scrollOffset = docHeight - visibleRect.origin.y - visibleRect.height
    let row = Int(scrollOffset / cellHeight)

    guard row != lastSentRow else { return }
    lastSentRow = row
    terminalView.performBindingAction("scroll_to_row:\(row)")
  }

  private func documentHeight() -> CGFloat {
    let contentHeight = scrollView.contentSize.height
    guard cellHeight > 0, scrollbarTotal > 0 else { return contentHeight }
    let documentGridHeight = CGFloat(scrollbarTotal) * cellHeight
    let padding = contentHeight - CGFloat(scrollbarLen) * cellHeight
    return documentGridHeight + padding
  }

  // MARK: - Legacy Scroller Support

  override public func updateTrackingAreas() {
    for area in trackingAreas {
      removeTrackingArea(area)
    }
    super.updateTrackingAreas()
    guard let scroller = scrollView.verticalScroller else { return }
    addTrackingArea(NSTrackingArea(
      rect: convert(scroller.bounds, from: scroller),
      options: [.mouseMoved, .activeInKeyWindow],
      owner: self,
      userInfo: nil
    ))
  }

  override public func mouseMoved(with event: NSEvent) {
    guard NSScroller.preferredScrollerStyle == .legacy else { return }
    scrollView.flashScrollers()
  }
}

// MARK: - NonScrollingScrollView

/// スクロールホイールイベントを ``TerminalView`` に直接転送する NSScrollView サブクラス。
private class NonScrollingScrollView: NSScrollView {
  weak var terminalView: TerminalView?

  override func scrollWheel(with event: NSEvent) {
    terminalView?.scrollWheel(with: event)
  }
}
