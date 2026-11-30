import AppKit
import CoreText
import TerminalSession

/// An AppKit terminal backed by a UI-independent PTY session and libghostty-vt.
public class TerminalView: NSView {
  public var onClose: (() -> Void)?
  public var onTitleChange: ((String) -> Void)?
  public var onHoverUrlChange: ((String?) -> Void)?
  public var onBell: (() -> Void)?
  public var onNewSplit: ((ghostty_action_split_direction_e) -> Void)?
  public var onGotoSplit: ((ghostty_action_goto_split_e) -> Void)?
  public var onPwdChange: ((String) -> Void)?
  public var onProgramStatus: ((ProgramStatusRecords) -> Void)?
  public var onCommandFinished: ((Int16, UInt64) -> Void)?
  public var onDesktopNotification: ((String, String) -> Void)?
  public var onBecomeFirstResponder: (() -> Void)?
  public var onGainKeyFocus: (() -> Void)?
  public var onConfigChange: (() -> Void)?
  public var onScrollbarUpdate: ((UInt64, UInt64, UInt64) -> Void)?
  public var onCellSizeChange: ((UInt32, UInt32) -> Void)?
  public var onChildExited: ((UInt32, UInt64) -> Void)?
  public var initialWorkingDirectory: String?
  public var herdrCore: HerdrCoreReference?
  public var onMissingRestoredTerminal: (() -> Void)?
  /// Set before the view joins a window to show a Rex block instead of a local shell.
  public var remotePane: RemotePaneReference?
  public var isChildExited: Bool {
    childExited
  }

  private var childExited = false
  public var currentWorkingDirectory: String? {
    workingDirectory
  }

  private var workingDirectory: String?
  /// The title the pane's program set (OSC 0/2), for naming the pane in clipboard prompts.
  var paneTitle: String?
  /// Clipboard questions this view has up (`TerminalView+Clipboard.swift`).
  let clipboardPrompts = ClipboardPrompts()
  /// Shows a clipboard question; tests replace it to answer without a sheet.
  var presentClipboardPrompt: @MainActor (NSAlert, NSWindow, @escaping (NSApplication.ModalResponse) -> Void) -> Void =
    TerminalView.showClipboardSheet
  /// Whether `window` holds the keyboard focus for its panes; tests replace it (a test
  /// process cannot make a window key).
  var windowHasKeyFocus: @MainActor (NSWindow) -> Bool = TerminalView.windowIsKeyOrShowingSheet

  var session: (any TerminalSessionProtocol)?
  var terminalFrame: TerminalFrame?
  var font: NSFont = .monospacedSystemFont(ofSize: 13, weight: .regular)
  var cellSize = NSSize(width: 8, height: 16)
  var fontSize: CGFloat = 13
  var currentCursor: NSCursor = .iBeam
  var markedTextStorage = NSMutableAttributedString()
  var markedSelectedRange = NSRange(location: NSNotFound, length: 0)
  var keyTextAccumulator: [String]?
  var currentKeyEvent: NSEvent?
  var mouseReporting = false
  var mousePressed = false
  var scrollRemainder: CGFloat = 0
  var cursorPhase = true
  var blinkTimer: Timer?
  var configObserver: (any NSObjectProtocol)?
  var tornDown = false
  var wantsFocus = true
  var tabVisible = true
  /// A remote session's connection state, drawn as a small badge (nil: none).
  var statusText: String?
  var glyphCache: [GlyphKey: CTLine] = [:]
  var fontCache: [UInt16: NSFont] = [:]
  lazy var searchController = SearchController(terminalView: self)

  override public var isFlipped: Bool {
    true
  }

  override public var acceptsFirstResponder: Bool {
    true
  }

  override public init(frame frameRect: NSRect) {
    super.init(frame: frameRect)
    wantsLayer = true
    applyConfiguration()
    configObserver = NotificationCenter.default.addObserver(
      forName: GhosttyApp.configChanged, object: nil, queue: .main
    ) { [weak self] _ in MainActor.assumeIsolated { self?.applyConfiguration() } }
    observeClipboardFocus()
    observeKeyWindowChanges()
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) {
    fatalError()
  }

  public func teardown() {
    guard !tornDown else { return }
    tornDown = true
    blinkTimer?.invalidate()
    blinkTimer = nil
    if let configObserver { NotificationCenter.default.removeObserver(configObserver) }
    configObserver = nil
    searchController.teardown()
    session?.close()
    session = nil
  }

  deinit {
    // Released without `teardown()`: its session may still wait on a question it had up.
    clipboardPrompts.denyAll()
  }

  override public func viewDidMoveToWindow() {
    super.viewDidMoveToWindow()
    // A question's sheet belongs to the window the view left (or the view has none now).
    clipboardPrompts.denyAll()
    guard window != nil, !tornDown else { return }
    if session == nil { createSession() }
    resizeSession()
  }

  override public func setFrameSize(_ newSize: NSSize) {
    super.setFrameSize(newSize)
    resizeSession()
  }

  override public func viewDidChangeBackingProperties() {
    super.viewDidChangeBackingProperties()
    resizeSession()
  }

  override public func becomeFirstResponder() -> Bool {
    let result = super.becomeFirstResponder()
    if result { session?.focus(true)
      onBecomeFirstResponder?()
      if window?.isKeyWindow == true { onGainKeyFocus?() }
      needsDisplay = true
    }
    return result
  }

  override public func resignFirstResponder() -> Bool {
    session?.focus(false)
    needsDisplay = true
    let resigned = super.resignFirstResponder()
    // Clipboard questions are only for the focused pane.
    if resigned { clipboardPrompts.denyAll() }
    return resigned
  }

  public func setOccluded(_ occluded: Bool) {
    tabVisible = !occluded
    needsDisplay = !occluded
    // Its questions would stay up for a pane the person no longer sees.
    if occluded { clipboardPrompts.denyAll() }
  }

  public func setFocus(_ focused: Bool) {
    wantsFocus = focused
    session?.focus(focused)
    needsDisplay = true
    if !focused { clipboardPrompts.denyAll() }
  }

  private func createSession() {
    guard !tornDown else { return }
    let settings = GhosttyApp.shared
    let session = makeSession()
    self.session = session
    do {
      try session.start(receive: { [weak self] event in
        DispatchQueue.main.async { [weak self] in self?.handle(event) }
      }, clipboard: SessionClipboard(settings: settings.clipboard) { [weak self] request, responder in
        // A read holds the session's queue until answered; never wait for the session from main.
        DispatchQueue.main.async { [weak self] in
          guard let self else { return responder.reply(.denied) }
          answerClipboard(request, responder)
        }
      })
    } catch {
      self.session = nil
      childExited = true
      onChildExited?(127, 0)
      NSLog("Terminal session failed: %@", String(describing: error))
    }
    session.configureColors(settings.colors)
    blinkTimer = Timer.scheduledTimer(withTimeInterval: 0.5, repeats: true) { [weak self] _ in
      MainActor.assumeIsolated {
        guard let self else { return }
        self.cursorPhase.toggle()
        if self.terminalFrame?.cursorBlinking == true { self.setNeedsDisplay(self.cursorRect) }
      }
    }
  }

  func applyConfiguration() {
    fontSize = GhosttyApp.shared.fontSize
    updateFont()
    session?.configureColors(GhosttyApp.shared.colors)
    session?.configureClipboard(GhosttyApp.shared.clipboard)
    onConfigChange?()
  }

  func updateFont() {
    font = NSFont(name: GhosttyApp.shared.fontFamily, size: fontSize)
      ?? .monospacedSystemFont(ofSize: fontSize, weight: .regular)
    fontCache.removeAll()
    glyphCache.removeAll()
    cellSize = NSSize(width: ceil(("M" as NSString).size(withAttributes: [.font: font]).width),
                      height: ceil(font.ascender - font.descender + font.leading + 2))
    resizeSession()
    needsDisplay = true
  }

  func resizeSession() {
    guard cellSize.width > 0, cellSize.height > 0, !tornDown else { return }
    let scale = window?.backingScaleFactor ?? 2
    session?.resize(columns: max(1, Int(bounds.width / cellSize.width)),
                    rows: max(1, Int(bounds.height / cellSize.height)),
                    cellWidth: Int(cellSize.width * scale), cellHeight: Int(cellSize.height * scale))
    onCellSizeChange?(UInt32(cellSize.width * scale), UInt32(cellSize.height * scale))
  }
}

extension TerminalView {
  private func handle(_ event: SessionEvent) {
    guard !tornDown else { return }
    switch event {
    case let .frame(frame):
      if let rects = applyFrame(frame) {
        rects.forEach { setNeedsDisplay($0) }
      } else {
        needsDisplay = true
      }
      mouseReporting = frame.mouseReporting
      onScrollbarUpdate?(frame.scrollTotal, frame.scrollOffset, frame.scrollLength)
    case let .title(title):
      paneTitle = title
      onTitleChange?(title)
    case let .workingDirectory(path):
      workingDirectory = path.isEmpty ? nil : path
      onPwdChange?(path)
    case let .programStatus(records): onProgramStatus?(records)
    case .bell: onBell?()
    case let .commandFinished(code, elapsed): onCommandFinished?(code, elapsed)
    case let .notification(title, body): onDesktopNotification?(title, body)
    case let .exited(code, elapsed):
      childExited = true
      onChildExited?(code, elapsed)
    case let .searchResults(total, selected):
      updateSearchTotal(total)
      updateSearchSelected(selected)
    case let .clipboard(text):
      NSPasteboard.general.clearContents()
      NSPasteboard.general.setString(text, forType: .string)
    case let .error(message): NSLog("Terminal: %@", message)
    case .restoreTargetMissing: onMissingRestoredTerminal?()
    case let .status(text):
      statusText = text
      needsDisplay = true
    }
  }

  private func makeSession() -> any TerminalSessionProtocol {
    if let herdrCore {
      return HerdrCoreSession(reference: herdrCore, restoring: onMissingRestoredTerminal != nil)
    }
    if let remotePane {
      // All panes of a Rex session share one control connection; this pane adds its data stream.
      let link = RexLinkRegistry.shared.link(sessionID: remotePane.sessionID)
      return RexRemoteSession(
        target: RexTarget(sessionID: remotePane.sessionID, blockID: remotePane.blockID,
                          exactBlock: remotePane.blockID != nil),
        clientName: "swift-terminal",
        ownership: .request,
        link: link
      )
    }
    let settings = GhosttyApp.shared
    let resources = Bundle.module.resourceURL?.appendingPathComponent("ghostty-resources").path
    let command = settings.command
    let executableShell = command.flatMap { FileManager.default.isExecutableFile(atPath: $0) ? $0 : nil }
    let configuration = SessionConfiguration(
      shell: executableShell ??
        (command == nil ? (ProcessInfo.processInfo.environment["SHELL"] ?? "/bin/zsh") : "/bin/sh"),
      arguments: executableShell == nil ? command.map { ["sh", "-lc", $0] } : nil,
      workingDirectory: initialWorkingDirectory ?? FileManager.default.homeDirectoryForCurrentUser.path,
      resourcesDirectory: resources
    )
    workingDirectory = configuration.workingDirectory
    return PTYSession(configuration: configuration)
  }
}
