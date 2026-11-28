import Foundation

/// A Lua `rex.ui` prompt the server asks connected apps to show (API revision 24+).
public struct RexPrompt: Sendable, Equatable {
  public struct Item: Sendable, Equatable {
    public var id: String
    public var title: String
    public var subtitle: String?
  }

  public var callID: String
  public var action: String?
  public var kind: String
  public var title: String
  public var placeholder: String?
  public var value: String?
  public var items: [Item]
  public var timeoutMilliseconds: Int

  static func parse(_ fields: JSONValue) -> Self? {
    guard let callID = fields["call_id"]?.string, let prompt = fields["prompt"] else { return nil }
    let items = (prompt["items"]?.array ?? []).compactMap { item -> Item? in
      guard let id = item["id"]?.string else { return nil }
      return Item(id: id, title: item["title"]?.string ?? id, subtitle: item["subtitle"]?.string)
    }
    return Self(
      callID: callID,
      action: fields["action"]?.string,
      kind: prompt["kind"]?.string ?? "",
      title: prompt["title"]?.string ?? "",
      placeholder: prompt["placeholder"]?.string,
      value: prompt["value"]?.string,
      items: items,
      timeoutMilliseconds: fields["timeout_ms"]?.int ?? 0
    )
  }
}

/// Control-connection events, decoded from the `event` envelope.
public enum RexControlEvent: Sendable, Equatable {
  /// An event inside `session_event`.
  case session(sessionID: String, type: String, payload: JSONValue)
  /// An event about the whole server (or one this client does not model).
  case server(type: String, payload: JSONValue)
  /// `event_dropped`: an event too large to send. Re-read what it would have changed.
  case dropped(eventType: String, sessionID: String?, blockID: String?)
  /// `seq` skipped ahead (for example an oversized event at a revision without `event_dropped`).
  case gap(expected: Int, received: Int)
  case promptRequested(RexPrompt)
  case promptEnded(callID: String, reason: String)

  static func parse(_ payload: JSONValue) -> Self? {
    guard let type = payload["type"]?.string else { return nil }
    let fields = payload["payload"] ?? .object([:])
    switch type {
    case "session_event":
      guard let sessionID = fields["session_id"]?.string, let inner = fields["event"],
            let innerType = inner["type"]?.string else { return nil }
      let innerFields = inner["payload"] ?? .object([:])
      if innerType == "event_dropped" { return dropped(innerFields, sessionID: sessionID) }
      return .session(sessionID: sessionID, type: innerType, payload: innerFields)
    case "event_dropped":
      return dropped(fields, sessionID: nil)
    case "client_prompt_requested":
      return RexPrompt.parse(fields).map { .promptRequested($0) }
    case "client_prompt_ended":
      guard let callID = fields["call_id"]?.string else { return nil }
      return .promptEnded(callID: callID, reason: fields["reason"]?.string ?? "")
    default:
      return .server(type: type, payload: fields)
    }
  }

  private static func dropped(_ fields: JSONValue, sessionID: String?) -> Self {
    .dropped(
      eventType: fields["event_type"]?.string ?? "",
      sessionID: fields["session_id"]?.string ?? sessionID,
      blockID: fields["block_id"]?.string
    )
  }
}

/// Tracks event `seq` on one connection. `seq` starts at 1 and restarts on every new connection.
public struct RexEventSequencer: Sendable {
  public enum Outcome: Sendable, Equatable {
    case next
    case gap(expected: Int)
    case stale
  }

  private var last = 0

  public var lastSeq: Int {
    last
  }

  public init() {}

  public mutating func accept(_ seq: Int) -> Outcome {
    guard seq > last else { return .stale }
    let expected = last + 1
    last = seq
    return seq == expected ? .next : .gap(expected: expected)
  }

  public mutating func reset() {
    last = 0
  }
}
