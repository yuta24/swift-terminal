import Foundation

/// Handshake state and byte accounting for one terminal stream across its data connections.
///
/// RESUME must carry the exact number of stream bytes used so far, across every connection,
/// excluding WELCOMEs. Every payload byte returned by `receive` is handed straight to the
/// session's byte queue, so "returned" and "used" are the same count.
struct RexDataStreamState {
  enum Event: Equatable {
    case welcome(RexDataHandshake.Welcome, resumed: Bool)
    case data(Data)
  }

  /// Latest WELCOME token. A credential: never log it.
  private(set) var token: Data?
  private(set) var nonce: UInt64?
  private(set) var holdMilliseconds: UInt32 = 0
  private(set) var receivedBytes: UInt64 = 0
  private(set) var awaitingWelcome = true
  /// Connections that completed a handshake (first HELLO plus each RESUME).
  private(set) var connections = 0

  mutating func receive(_ message: Data) throws -> Event {
    guard awaitingWelcome else {
      receivedBytes += UInt64(message.count)
      return .data(message)
    }
    switch try RexDataHandshake.parseReply(message) {
    case let .reject(reason):
      throw RexError.dataRejected(reason: reason)
    case let .welcome(welcome):
      if let nonce, welcome.nonce != nonce {
        throw RexError.protocolViolation("channel nonce changed on resume")
      }
      let resumed = nonce != nil
      token = welcome.reconnectToken
      nonce = welcome.nonce
      holdMilliseconds = welcome.resumeHoldMilliseconds
      awaitingWelcome = false
      connections += 1
      return .welcome(welcome, resumed: resumed)
    }
  }

  /// The connection dropped: the first message on the next one must be a WELCOME.
  mutating func connectionLost() {
    awaitingWelcome = true
  }

  /// RESUME for the next connection; nil before any WELCOME (start over with a ticket instead).
  func resumeMessage() -> Data? {
    token.map { RexDataHandshake.resume(token: $0, bytesReceived: receivedBytes) }
  }

  /// Whether a stream that ended with `error` is waiting for a RESUME.
  static func canResume(after error: Error?) -> Bool {
    guard let error else { return false } // 1000: the stream ended
    switch error {
    case let RexError.closed(code, reason):
      // 1001 keepalive timeout can resume; 1001 data provider canceled cannot.
      if code == 1001 { return reason != "data provider canceled" }
      return ![1000, 1002, 1008, 1011, 1013, 4000].contains(code)
    case RexError.dataRejected, RexError.protocolViolation, RexError.snapshot:
      return false
    default:
      return true
    }
  }
}
