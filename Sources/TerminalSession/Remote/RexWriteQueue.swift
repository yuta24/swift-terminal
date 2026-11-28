import Foundation

/// Splits input bytes into `com.superlogical.terminal.write` strings that fit the server's
/// `limits.max_message_bytes` once JSON-escaped. The method takes a string, so bytes that are
/// not valid UTF-8 cannot be sent; they are dropped and counted.
enum RexWriteChunker {
  struct Chunk: Equatable {
    var text: String
    /// Input bytes this chunk accounts for (sent plus dropped).
    var consumed: Int
    var dropped: Int
  }

  /// Room left for `data` after the request envelope, capped so one write never hogs the connection.
  static func budget(maxMessageBytes: Int) -> Int {
    max(64, min(maxMessageBytes - 1024, 256 * 1024))
  }

  static func take(from data: Data, maxMessageBytes: Int) -> Chunk {
    let budget = budget(maxMessageBytes: maxMessageBytes)
    var scalars = String.UnicodeScalarView()
    var used = 0, consumed = 0, dropped = 0
    var iterator = data.makeIterator()
    var parser = Unicode.UTF8.ForwardParser()
    loop: while true {
      switch parser.parseScalar(from: &iterator) {
      case let .valid(encoded):
        let scalar = Unicode.UTF8.decode(encoded)
        let cost = jsonCost(scalar)
        if used + cost > budget, used > 0 { break loop }
        used += cost
        consumed += encoded.count
        scalars.append(scalar)
      case let .error(length):
        consumed += length
        dropped += length
      case .emptyInput:
        break loop
      }
    }
    return Chunk(text: String(scalars), consumed: consumed, dropped: dropped)
  }

  /// Bytes the scalar takes inside a JSON string (control characters become `\u00XX`).
  static func jsonCost(_ scalar: Unicode.Scalar) -> Int {
    switch scalar.value {
    case 0 ..< 0x20: 6
    case 0x22, 0x5C: 2
    default: UTF8.width(scalar)
    }
  }
}

/// Ordered terminal input waiting for the server, one write in flight at a time.
struct RexWriteQueue {
  private(set) var pending = Data()
  /// Input bytes of the write the server has not answered yet.
  private(set) var inFlight: Int?
  /// Identifies the write in flight: only its own answer completes it.
  private(set) var inFlightID: Int?
  /// The control generation the write in flight went on: only losing that connection abandons it.
  private(set) var inFlightControl: Int?
  private var lastID = 0
  private var inFlightData = Data()
  private(set) var droppedBytes = 0

  mutating func enqueue(_ data: Data) {
    pending.append(data)
  }

  /// The next string to send, if nothing is in flight, sent on control generation `control`.
  /// `inFlightID` names it.
  mutating func next(maxMessageBytes: Int, control: Int = 0) -> String? {
    while inFlight == nil, !pending.isEmpty {
      let chunk = RexWriteChunker.take(from: pending, maxMessageBytes: maxMessageBytes)
      pending.removeFirst(chunk.consumed)
      droppedBytes += chunk.dropped
      guard !chunk.text.isEmpty else { continue }
      inFlight = chunk.consumed
      inFlightControl = control
      lastID += 1
      inFlightID = lastID
      inFlightData = Data(chunk.text.utf8)
      return chunk.text
    }
    return nil
  }

  /// The server answered the write in flight (success or error).
  mutating func completed() {
    inFlight = nil
    inFlightControl = nil
    inFlightID = nil
    inFlightData = Data()
  }

  /// The write was certainly not sent (no connection): put it back in front, in order.
  mutating func retryInFlight() {
    guard inFlight != nil else { return }
    pending = inFlightData + pending
    completed()
  }

  /// The connection dropped before the answer: the write may or may not have reached the
  /// terminal, so it is never sent again (typing twice is worse than losing a keystroke).
  /// Returns the abandoned byte count.
  @discardableResult
  mutating func abandonInFlight() -> Int {
    defer { completed() }
    return inFlight ?? 0
  }
}
