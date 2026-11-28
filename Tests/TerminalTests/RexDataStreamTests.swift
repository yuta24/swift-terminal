import Foundation
@testable import TerminalSession
import Testing

/// Fixtures for RESUME byte accounting across data connections.
@Suite("Rex data resume")
struct RexDataStreamTests {
  static let nonce: UInt64 = 0x0102_0304_0506_0708

  /// WELCOME: 0x81, token(16), 3 zero bytes, hold ms (u32 LE), nonce (u64 LE).
  static func welcome(tokenByte: UInt8, hold: UInt32 = 60000, nonce: UInt64 = nonce) -> Data {
    var data = Data([0x81])
    data.append(Data(repeating: tokenByte, count: 16))
    data.append(contentsOf: [0, 0, 0])
    data.append(contentsOf: (0 ..< 4).map { UInt8((hold >> UInt32(8 * $0)) & 0xFF) })
    data.append(contentsOf: (0 ..< 8).map { UInt8((nonce >> UInt64(8 * $0)) & 0xFF) })
    return data
  }

  static func littleEndian(_ data: Data) -> UInt64 {
    data.enumerated().reduce(UInt64(0)) { $0 | UInt64($1.element) << UInt64(8 * $1.offset) }
  }

  @Test func countsStreamBytesButNotWelcomes() throws {
    var stream = RexDataStreamState()
    #expect(stream.resumeMessage() == nil) // nothing to resume before a WELCOME
    guard case let .welcome(first, resumed) = try stream.receive(Self.welcome(tokenByte: 0xA1)) else {
      Issue.record("no welcome")
      return
    }
    #expect(!resumed && first.nonce == Self.nonce && first.resumeHoldMilliseconds == 60000)
    #expect(stream.receivedBytes == 0)

    let snapshot = Data(repeating: 0x5A, count: 4093)
    let live = Data("\u{1b}[31mhi\u{1b}[0m\r\n".utf8)
    #expect(try stream.receive(snapshot) == .data(snapshot))
    #expect(try stream.receive(live) == .data(live))
    #expect(stream.receivedBytes == UInt64(snapshot.count + live.count))

    stream.connectionLost()
    let resume = try #require(stream.resumeMessage())
    #expect(resume.count == 25)
    #expect(resume.first == 0x02)
    #expect(resume[1 ..< 17] == Data(repeating: 0xA1, count: 16))
    #expect(Self.littleEndian(resume[17 ..< 25]) == UInt64(snapshot.count + live.count))
  }

  @Test func resumeUsesTheLatestTokenAndKeepsCountingAcrossConnections() throws {
    var stream = RexDataStreamState()
    _ = try stream.receive(Self.welcome(tokenByte: 0x01))
    _ = try stream.receive(Data(count: 1000))
    stream.connectionLost()
    #expect(try Self.littleEndian(#require(stream.resumeMessage())[17...]) == 1000)

    // The resumed connection's WELCOME is not stream data and replaces the token.
    #expect(try stream.receive(Self.welcome(tokenByte: 0x02)) == .welcome(
      RexDataHandshake.Welcome(reconnectToken: Data(repeating: 0x02, count: 16),
                               resumeHoldMilliseconds: 60000, nonce: Self.nonce),
      resumed: true
    ))
    _ = try stream.receive(Data(count: 1))
    _ = try stream.receive(Data(count: 65536))
    stream.connectionLost()
    let resume = try #require(stream.resumeMessage())
    #expect(resume[1 ..< 17] == Data(repeating: 0x02, count: 16))
    #expect(Self.littleEndian(resume[17...]) == 1000 + 1 + 65536)
    #expect(stream.connections == 2)

    // A drop before the next WELCOME changes nothing: same token, same count.
    stream.connectionLost()
    #expect(stream.resumeMessage() == resume)
  }

  @Test func refusesAChangedNonceAndReportsRejects() throws {
    var stream = RexDataStreamState()
    _ = try stream.receive(Self.welcome(tokenByte: 0x01))
    stream.connectionLost()
    #expect(throws: RexError.self) { try stream.receive(Self.welcome(tokenByte: 0x02, nonce: 99)) }

    var rejected = RexDataStreamState()
    #expect(throws: RexError.self) { try rejected.receive(Data([0x82, 0x03])) }
    #expect(rejected.receivedBytes == 0)
    #expect(throws: RexError.self) { try rejected.receive(Data("not a handshake".utf8)) }
  }

  @Test func whichDropsCanResume() {
    #expect(!RexDataStreamState.canResume(after: nil))
    #expect(RexDataStreamState.canResume(after: RexError.connectionClosed("connection dropped")))
    #expect(RexDataStreamState.canResume(after: RexError.closed(code: 1001, reason: "keepalive timeout")))
    #expect(!RexDataStreamState.canResume(after: RexError.closed(code: 1001, reason: "data provider canceled")))
    #expect(!RexDataStreamState.canResume(after: RexError.closed(code: 4000, reason: "block closed")))
    #expect(!RexDataStreamState.canResume(after: RexError.closed(code: 1013, reason: "data reconnect required")))
    #expect(!RexDataStreamState.canResume(after: RexError.dataRejected(reason: 3)))
    #expect(RexDataStreamState.canResume(after: POSIXError(.ECONNRESET)))
  }

  @Test func bytesHandedToTheQueueMatchTheResumeCount() throws {
    // Every payload `receive` returns is appended to the byte queue the snapshot decoder reads.
    var stream = RexDataStreamState()
    let queue = RexByteQueue()
    _ = try stream.receive(Self.welcome(tokenByte: 7))
    for size in [1, 17, 4096, 3, 9000] {
      if case let .data(payload) = try stream.receive(Data(count: size)) { queue.append(payload) }
    }
    queue.close(nil)
    var total = 0
    var buffer = [UInt8](repeating: 0, count: 1000)
    while let count = buffer.withUnsafeMutableBufferPointer({ queue.read(into: $0.baseAddress!, capacity: 1000) }),
          count > 0 {
      total += count
    }
    #expect(UInt64(total) == stream.receivedBytes)
  }

  @Test func welcomeParsesResumed() throws {
    let json = try JSONValue.parse(Data("""
    {"type":"welcome","protocol":"rex.control.v1","api_revision":24,"limits":{"max_message_bytes":1048576},
     "client":{"id":"client:a","reconnect_token":"t","resumed":true}}
    """.utf8))
    let welcome = try RexWelcome.parse(json)
    #expect(welcome.resumed)
    #expect(welcome.description.contains("resumed: true"))
  }
}
