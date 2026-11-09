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

public struct TerminalCell: Sendable {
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
  case bell
  /// Exit code and elapsed nanoseconds (matching TerminalView.onCommandFinished).
  case commandFinished(Int16, UInt64)
  case notification(String, String)
  case exited(UInt32, UInt64)
  case searchResults(Int, Int?)
  case clipboard(String)
  case error(String)
}

/// Value-only requests and events form the boundary for a future daemon transport.
/// Callbacks arrive on the session queue; clients choose their UI executor.
/// No UI objects or borrowed libghostty pointers cross this boundary.
public protocol TerminalSessionProtocol: AnyObject, Sendable {
  func start(receive: @escaping @Sendable (SessionEvent) -> Void) throws
  func send(_ data: Data)
  func key(_ input: TerminalKeyInput)
  func configureColors(_ values: [String: String])
  func paste(_ text: String)
  func resize(columns: Int, rows: Int, cellWidth: Int, cellHeight: Int)
  func scroll(delta: Int)
  func scroll(toRow: Int)
  func select(x: Int, y: Int, phase: Int, clicks: Int, rectangle: Bool)
  func selectAll()
  func copySelection()
  func search(_ query: String?)
  func navigateSearch(forward: Bool)
  func mouse(x: Double, y: Double, button: UInt32, action: UInt32, modifiers: UInt16)
  func focus(_ focused: Bool)
  func close()
}

public struct SessionConfiguration: Sendable {
  public var shell: String
  public var arguments: [String]?
  public var workingDirectory: String
  public var environment: [String: String]
  public var resourcesDirectory: String?
  public init(shell: String = ProcessInfo.processInfo.environment["SHELL"] ?? "/bin/zsh",
              arguments: [String]? = nil,
              workingDirectory: String = FileManager.default.homeDirectoryForCurrentUser.path,
              environment: [String: String] = ProcessInfo.processInfo.environment,
              resourcesDirectory: String? = nil) {
    self.shell = shell
    self.arguments = arguments
    self.workingDirectory = workingDirectory
    self.environment = environment
    self.resourcesDirectory = resourcesDirectory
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
