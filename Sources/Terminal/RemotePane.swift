import Foundation
import TerminalSession

/// A pane that shows a block of a Rex session instead of a local shell.
/// A tab holds one reference (`blockID` nil: the focused terminal); its panes use references with a block.
public struct RemotePaneReference: Codable, Hashable, Sendable {
  public var sessionID: String
  /// nil: the session's focused terminal block when attaching.
  public var blockID: String?
  public var label: String

  public init(sessionID: String, blockID: String? = nil, label: String) {
    self.sessionID = sessionID
    self.blockID = blockID
    self.label = label
  }
}

/// Reads what the local Rex server offers, for the "Open Rex Session" picker.
public enum RexSessionBrowser {
  /// The session's active window layout, read over a short-lived connection (session.view needs an attach, which
  /// is dropped again on close), so a new tab can start with the
  /// right panes. Nil if the session has no terminal layout.
  public static func layout(
    sessionID: String, socketPath: String = RexAPI.defaultSocketPath
  ) async throws -> RexWindowLayout? {
    var info = RexControlClient.ClientInfo()
    info.name = "swift-terminal session picker"
    let control = try await RexControlClient.connect(socketPath: socketPath, client: info)
    defer { Task { await control.close() } }
    _ = try await control.call("session.attach", .object(["session_id": .string(sessionID)]))
    let view = try await control.call("session.view", .object(["session_id": .string(sessionID)]))
    return RexWindowLayout.make(from: RexSessionView(json: view))
  }

  public static func listSessions(socketPath: String = RexAPI.defaultSocketPath) async throws -> [RemotePaneReference] {
    var info = RexControlClient.ClientInfo()
    info.name = "swift-terminal session picker"
    let control = try await RexControlClient.connect(socketPath: socketPath, client: info)
    defer { Task { await control.close() } }
    let list = try await control.call("session.list")
    return (list["sessions"]?.array ?? []).compactMap { session in
      guard let id = session["session_id"]?.string else { return nil }
      return RemotePaneReference(sessionID: id, label: session["label"]?.string ?? id)
    }
  }
}
