import Foundation
import Synchronization

/// Layout and focus operations. Each one is a documented method; the new layout comes back
/// through `session_view_changed` and `Event.view`, never from local edits.
extension RexSessionLink {
  public enum SplitDirection: String, Sendable {
    case horizontal, vertical
  }

  public enum Side: String, Sendable {
    case before, after
  }

  public enum FocusDirection: String, Sendable {
    case left, right, up, down
  }

  private func request(_ method: String, _ fields: [String: JSONValue]) async throws -> JSONValue {
    guard let sessionID else { throw RexError.notSent("\(method): not attached") }
    var payload = fields
    payload["session_id"] = .string(sessionID)
    return try await call(method, .object(payload))
  }

  /// `session.new_split`: a new shell beside `block`, focused. Returns the new block's ID.
  /// `cwd` is the shell flavor's `cwd` option; nil starts where a new shell would.
  @discardableResult
  public func split(block: String, direction: SplitDirection, side: Side,
                    flavor: String = RexAPI.shellFlavor, cwd: String? = nil) async throws -> String? {
    var node: [String: JSONValue] = ["flavor": .string(flavor)]
    if let cwd { node["options"] = .object(["cwd": .string(cwd)]) }
    let result = try await request("session.new_split", [
      "anchor_id": .string(block),
      "direction": .string(direction.rawValue),
      "side": .string(side.rawValue),
      "ratio": .double(0.5),
      "layout": .object(["block": .object(node)]),
      "focus": .bool(true)
    ])
    return result["block_ids"]?.array?.first?.string
  }

  /// A new shell beside `block` in `block`'s working directory when Rex knows it. If the server
  /// refuses the directory (it may be gone), splits again without one.
  @discardableResult
  public func splitInheritingDirectory(block: String, direction: SplitDirection, side: Side) async throws -> String? {
    guard let cwd = await workingDirectory(block: block) else {
      return try await split(block: block, direction: direction, side: side)
    }
    do {
      return try await split(block: block, direction: direction, side: side, cwd: cwd)
    } catch let RexError.remote(code, _, _) where code == "bad_request" || code == "internal" {
      count("split_cwd_refused")
      return try await split(block: block, direction: direction, side: side)
    }
  }

  /// Where a new shell beside `block` should start: the directory its program last reported
  /// (`com.superlogical.terminal.pwd`, OSC 7), else its foreground process's, else its shell's
  /// (`com.superlogical.terminal.process`). Nil when Rex knows none, or when the block is not a
  /// plain shell (it may run on another host, whose paths mean nothing to a new local shell).
  public func workingDirectory(block: String) async -> String? {
    guard let source = view?.block(block), source.isTerminal,
          source.flavor == nil || source.flavor == RexAPI.shellFlavor else { return nil }
    let fields: [String: JSONValue] = ["block_id": .string(block), "args": .object([:])]
    if let reported = try? await request("com.superlogical.terminal.pwd", fields),
       let path = Self.directory(fromPwd: reported) {
      return path
    }
    if let process = try? await request("com.superlogical.terminal.process", fields) {
      return Self.directory(fromProcess: process)
    }
    return nil
  }

  /// `pwd` is a file:// (or kitty-shell-cwd://) URL from OSC 7, or a plain path. Remote hosts
  /// are refused, as for local panes.
  static func directory(fromPwd result: JSONValue) -> String? {
    guard let pwd = result["pwd"]?.string, !pwd.isEmpty else { return nil }
    return VTScreen.workingDirectoryPath(pwd)
  }

  static func directory(fromProcess result: JSONValue) -> String? {
    for key in ["foreground", "child"] {
      if let cwd = result[key]?["cwd"]?.string, cwd.hasPrefix("/") { return cwd }
    }
    return nil
  }

  /// `session.zoom_block`; `zoom` nil toggles. Returns whether the block is zoomed afterwards.
  @discardableResult
  public func zoom(block: String, zoom: Bool? = nil) async throws -> Bool {
    var fields: [String: JSONValue] = ["block_id": .string(block)]
    if let zoom { fields["zoom"] = .bool(zoom) }
    return try await request("session.zoom_block", fields)["zoomed"]?.bool ?? false
  }

  public func focus(block: String) async throws {
    _ = try await request("session.focus_block", ["block_id": .string(block)])
  }

  public func focus(direction: FocusDirection) async throws {
    _ = try await request("session.focus_direction", ["direction": .string(direction.rawValue), "wrap": .bool(false)])
  }

  public func focusNext(wrap: Bool = true) async throws {
    _ = try await request("session.focus_next_pane", ["wrap": .bool(wrap)])
  }

  public func focusPrevious(wrap: Bool = true) async throws {
    _ = try await request("session.focus_previous_pane", ["wrap": .bool(wrap)])
  }

  /// `block.close`: ends the program in the block; closes its window if it was the last one.
  /// With `undoable` (a person closed it), the server holds the block for about a minute so that
  /// `undoClose()` on this link can put it back.
  public func close(block: String, undoable: Bool = false) async throws {
    var fields: [String: JSONValue] = ["block_id": .string(block)]
    if undoable { fields["undoable"] = .bool(true) }
    _ = try await request("block.close", fields)
  }

  /// `client.undo_close`: reopens this client's newest undoable close, where it was, focused.
  /// Returns the reopened block, or nil when there is nothing left to reopen (`not_found`).
  /// A new client (after a long disconnect) has no closes to undo.
  @discardableResult
  public func undoClose() async throws -> String? {
    do {
      let result = try await call("client.undo_close", .object([:]))
      return result["block_id"]?.string
    } catch let RexError.remote(code, _, _) where code == "not_found" {
      return nil
    }
  }

  /// `session.resize_pane`: the border between a block on the before side and one on the after side.
  public func resizePane(direction: SplitDirection, before: String, after: String, ratio: Double) async throws {
    _ = try await request("session.resize_pane", [
      "direction": .string(direction.rawValue),
      "before_block_id": .string(before),
      "after_block_id": .string(after),
      "ratio": .double(ratio)
    ])
  }
}

/// Shares one link per Rex session between panes and the tab that lays them out.
public final class RexLinkRegistry: Sendable {
  public static let shared = RexLinkRegistry()

  private let links = Mutex<[String: RexSessionLink]>([:])

  /// The live link for the session, or a new one. The caller retains it.
  ///
  /// The existing link is counted under the registry lock and its own lock (`retainIfUsable`), so
  /// a last `release()` on another thread either happens first (the link is closing: a new one is
  /// made) or after this count (the link stays open).
  public func link(socketPath: String = RexAPI.defaultSocketPath, sessionID: String,
                   clientName: String = "swift-terminal") -> RexSessionLink {
    let key = socketPath + "\n" + sessionID
    return links.withLock { links -> RexSessionLink in
      if let existing = links[key], existing.retainIfUsable() { return existing }
      let created = RexSessionLink(socketPath: socketPath, sessionID: sessionID, clientName: clientName)
      links[key] = created
      created.onClose.withLock { onClose in
        onClose = { [weak self, weak created] in
          self?.links.withLock { links in
            if let created, links[key] === created { links[key] = nil }
          }
        }
      }
      created.retain()
      return created
    }
  }
}
