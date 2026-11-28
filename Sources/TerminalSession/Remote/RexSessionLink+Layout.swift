import Foundation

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
  @discardableResult
  public func split(block: String, direction: SplitDirection, side: Side,
                    flavor: String = "com.superlogical.terminal.shell") async throws -> String? {
    let result = try await request("session.new_split", [
      "anchor_id": .string(block),
      "direction": .string(direction.rawValue),
      "side": .string(side.rawValue),
      "ratio": .double(0.5),
      "layout": .object(["block": .object(["flavor": .string(flavor)])]),
      "focus": .bool(true)
    ])
    return result["block_ids"]?.array?.first?.string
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
public final class RexLinkRegistry: @unchecked Sendable {
  public static let shared = RexLinkRegistry()

  private let links = RexLocked<[String: RexSessionLink]>([:])

  /// The live link for the session, or a new one. The caller retains it.
  public func link(socketPath: String = RexAPI.defaultSocketPath, sessionID: String,
                   clientName: String = "swift-terminal") -> RexSessionLink {
    let key = socketPath + "\n" + sessionID
    let link = links.withLock { links -> RexSessionLink in
      if let existing = links[key], existing.isUsable { return existing }
      let created = RexSessionLink(socketPath: socketPath, sessionID: sessionID, clientName: clientName)
      links[key] = created
      created.onClose.value = { [weak self, weak created] in
        self?.links.withLock { links in
          if let created, links[key] === created { links[key] = nil }
        }
      }
      return created
    }
    link.retain()
    return link
  }
}
