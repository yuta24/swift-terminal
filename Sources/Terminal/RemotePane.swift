import Foundation
import TerminalSession

/// A pane that shows a block of a Rex session instead of a local shell.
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
