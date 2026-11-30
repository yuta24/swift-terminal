import Foundation

public struct TerminalColor: Sendable, Equatable {
  public var red: UInt8
  public var green: UInt8
  public var blue: UInt8
  public init(_ red: UInt8, _ green: UInt8, _ blue: UInt8) {
    self.red = red
    self.green = green
    self.blue = blue
  }
}

public struct TerminalCell: Sendable, Equatable {
  public var text: String
  public var foreground: TerminalColor
  public var background: TerminalColor
  public var flags: UInt16
  public var width: Int
  public var selected: Bool
}

public struct TerminalFrame: Sendable {
  public var columns: Int
  public var rows: [[TerminalCell]]
  public var background: TerminalColor
  public var cursorColor: TerminalColor
  public var cursorColumn: Int
  public var cursorRow: Int
  public var cursorVisible: Bool
  public var cursorStyle: UInt32
  public var mouseReporting: Bool
  public var cursorBlinking: Bool
  public var scrollTotal: UInt64
  public var scrollOffset: UInt64
  public var scrollLength: UInt64
}

public enum SessionEvent: Sendable {
  case frame(TerminalFrame)
  case title(String)
  case workingDirectory(String)
  case programStatus(ProgramStatusRecords)
  case bell
  /// Exit code and elapsed nanoseconds (matching TerminalView.onCommandFinished).
  case commandFinished(Int16, UInt64)
  case notification(String, String)
  case exited(UInt32, UInt64)
  case searchResults(Int, Int?)
  case clipboard(String)
  case error(String)
  /// A short connection state to show over the pane (such as "reconnecting"), or nil to hide it.
  /// Only remote sessions send it.
  case status(String?)
  /// The saved terminal disappeared before its first restored attach.
  case restoreTargetMissing
}

/// Value-only requests and events form the boundary for a future daemon transport.
/// Callbacks arrive on the session queue; clients choose their UI executor.
/// No UI objects or borrowed libghostty pointers cross this boundary.
/// Programs' clipboard requests that need an answer go to `SessionClipboard.handler` as
/// values, and the handler answers through a `ClipboardResponder`.
public protocol TerminalSessionProtocol: AnyObject, Sendable {
  func start(receive: @escaping @Sendable (SessionEvent) -> Void, clipboard: SessionClipboard) throws
  func send(_ data: Data)
  func key(_ input: TerminalKeyInput)
  func configureColors(_ values: [String: String])
  /// Changes the clipboard policy given to `start` (for example after a settings reload).
  func configureClipboard(_ settings: ClipboardSettings)
  func paste(_ text: String)
  func resize(columns: Int, rows: Int, cellWidth: Int, cellHeight: Int)
  func scroll(delta: Int)
  func scroll(toRow: Int)
  func select(_ input: TerminalSelectionInput)
  func selectAll()
  func copySelection()
  func search(_ query: String?)
  func navigateSearch(forward: Bool)
  func mouse(x: Double, y: Double, button: UInt32, action: UInt32, modifiers: UInt16)
  func focus(_ focused: Bool)
  func close()
}

public struct SessionConfiguration: Sendable {
  /// Ghostty's pre-compression default, 10 MB. libghostty-vt itself defaults to 10,000 bytes.
  public static let defaultScrollbackMaxBytes = 10_000_000
  public var shell: String
  public var arguments: [String]?
  public var workingDirectory: String
  public var environment: [String: String]
  public var resourcesDirectory: String?
  public var scrollbackMaxBytes: Int
  public init(shell: String = ProcessInfo.processInfo.environment["SHELL"] ?? "/bin/zsh",
              arguments: [String]? = nil,
              workingDirectory: String = FileManager.default.homeDirectoryForCurrentUser.path,
              environment: [String: String] = ProcessInfo.processInfo.environment,
              resourcesDirectory: String? = nil,
              scrollbackMaxBytes: Int = defaultScrollbackMaxBytes) {
    self.shell = shell
    self.arguments = arguments
    self.workingDirectory = workingDirectory
    self.environment = environment
    self.resourcesDirectory = resourcesDirectory
    self.scrollbackMaxBytes = scrollbackMaxBytes
  }
}

extension TerminalSessionProtocol {
  /// Starts without a clipboard handler: programs' reads are denied, writes allowed.
  public func start(receive: @escaping @Sendable (SessionEvent) -> Void) throws {
    try start(receive: receive, clipboard: SessionClipboard())
  }

  public func select(x: Int, y: Int, phase: Int, clicks: Int, rectangle: Bool) {
    select(TerminalSelectionInput(x: x, y: y, phase: phase, clicks: clicks, rectangle: rectangle))
  }
}

/// Pointer input for the libghostty-vt selection gesture.
/// `phase` is 0 press, 1 drag, 2 release. Pixel positions are backing pixels
/// relative to the top-left of the grid and may lie outside it to request autoscroll.
public struct TerminalSelectionInput: Sendable {
  public var x: Int
  public var y: Int
  public var phase: Int
  public var clicks: Int
  public var rectangle: Bool
  public var pixelX: Double?
  public var pixelY: Double?

  public init(x: Int, y: Int, phase: Int, clicks: Int, rectangle: Bool,
              pixelX: Double? = nil, pixelY: Double? = nil) {
    self.x = x
    self.y = y
    self.phase = phase
    self.clicks = clicks
    self.rectangle = rectangle
    self.pixelX = pixelX
    self.pixelY = pixelY
  }
}

public struct TerminalKeyInput: Sendable {
  public var code: UInt32
  public var modifiers: UInt16
  public var consumedModifiers: UInt16
  public var text: String
  public var unshifted: UInt32
  public var action: UInt32
  public var composing: Bool

  /// A direct, value-only representation of the VT key encoder inputs.
  public init(code: UInt32, modifiers: UInt16, consumedModifiers: UInt16,
              text: String, unshifted: UInt32, action: UInt32, composing: Bool) {
    self.code = code
    self.modifiers = modifiers
    self.consumedModifiers = consumedModifiers
    self.text = text
    self.unshifted = unshifted
    self.action = action
    self.composing = composing
  }
}
