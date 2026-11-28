import Foundation
import GhosttyVt
@testable import TerminalSession
import Testing

// Fixtures for the Rex client: RFC 6455 framing, the control/data handshakes, the rex1 APC
// filter, key events, and a real libghostty-vt snapshot round trip through the blocking decoder.

private func bytes(_ text: String) -> Data {
  Data(text.utf8)
}

private func apc(_ body: String) -> String {
  "\u{1b}_" + body + "\u{1b}\\"
}

@Suite("WebSocket framing")
struct WebSocketFramingTests {
  @Test func clientFrameMatchesRFCExample() {
    let frame = WebSocketFrameEncoder.encode(
      opcode: .text, payload: bytes("Hello"), maskKey: [0x37, 0xFA, 0x21, 0x3D]
    )
    #expect([UInt8](frame) == [0x81, 0x85, 0x37, 0xFA, 0x21, 0x3D, 0x7F, 0x9F, 0x4D, 0x51, 0x58])
  }

  @Test func decodesFramesSplitAtEveryByte() throws {
    let wire: [UInt8] = [0x81, 0x05, 0x48, 0x65, 0x6C, 0x6C, 0x6F, // unmasked "Hello"
                         0x81, 0x85, 0x37, 0xFA, 0x21, 0x3D, 0x7F, 0x9F, 0x4D, 0x51, 0x58] // masked "Hello"
    var decoder = WebSocketFrameDecoder()
    var frames = [WebSocketFrame]()
    for byte in wire {
      decoder.append(Data([byte]))
      while let frame = try decoder.nextFrame() {
        frames.append(frame)
      }
    }
    let expected = WebSocketFrame(fin: true, opcode: 1, payload: bytes("Hello"))
    #expect(frames == [expected, expected])
  }

  @Test(arguments: [0, 125, 126, 300, 65535, 65536, 70000])
  func roundTripsEveryLengthEncoding(size: Int) throws {
    let payload = Data((0 ..< size).map { UInt8(truncatingIfNeeded: $0 &* 7) })
    let wire = WebSocketFrameEncoder.encode(opcode: .binary, payload: payload, maskKey: [1, 2, 3, 4])
    var decoder = WebSocketFrameDecoder()
    decoder.append(wire)
    let frame = try #require(try decoder.nextFrame())
    #expect(frame.payload == payload)
    #expect(frame.opcode == 2)
    #expect(try decoder.nextFrame() == nil)
  }

  @Test func rejectsReservedBitsAndOversizedFrames() {
    var reserved = WebSocketFrameDecoder()
    reserved.append(Data([0xC1, 0x00]))
    #expect(throws: WebSocketError.self) { try reserved.nextFrame() }
    var large = WebSocketFrameDecoder(maxPayload: 100)
    large.append(Data([0x82, 126, 0x01, 0x00]))
    #expect(throws: WebSocketError.self) { try large.nextFrame() }
  }

  @Test func assemblesFragmentsAroundAControlFrame() throws {
    var assembler = WebSocketMessageAssembler()
    let first = WebSocketFrame(fin: false, opcode: 1, payload: bytes("Hel"))
    let ping = WebSocketFrame(fin: true, opcode: 9, payload: Data())
    let last = WebSocketFrame(fin: true, opcode: 0, payload: bytes("lo"))
    #expect(try assembler.push(first) == nil)
    #expect(try assembler.push(ping) == .ping(Data()))
    #expect(try assembler.push(last) == .text("Hello"))
    let close = WebSocketFrame(fin: true, opcode: 8, payload: Data([0x03, 0xF5]) + bytes("data reconnect required"))
    #expect(try assembler.push(close) == .close(code: 1013, reason: "data reconnect required"))
  }

  @Test func upgradeResponseIsValidatedAndLeavesTrailingBytes() throws {
    let key = "dGhlIHNhbXBsZSBub25jZQ=="
    #expect(WebSocketHandshake.acceptValue(for: key) == "s3pPLMBiTxaQ9kYGzzhZRbK+xOo=")
    let head = "HTTP/1.1 101 Switching Protocols\r\nUpgrade: websocket\r\nConnection: Upgrade\r\n"
      + "sec-websocket-accept: s3pPLMBiTxaQ9kYGzzhZRbK+xOo=\r\nSec-WebSocket-Protocol: rex.control.v1\r\n\r\n"
    let response = bytes(head) + Data([0x81, 0x00])
    #expect(try WebSocketHandshake.consumeResponse(response.prefix(20), key: key, subprotocol: "rex.control.v1") == nil)
    let consumed = try WebSocketHandshake.consumeResponse(response, key: key, subprotocol: "rex.control.v1")
    #expect(consumed == head.utf8.count)
    #expect(throws: WebSocketError.self) {
      try WebSocketHandshake.consumeResponse(response, key: key, subprotocol: "rex.data.terminal.v1")
    }
    #expect(throws: WebSocketError.self) {
      try WebSocketHandshake.consumeResponse(bytes("HTTP/1.1 403 Forbidden\r\n\r\n"), key: key, subprotocol: "x")
    }
    let request = String(bytes: WebSocketHandshake.request(
      path: "/api/data", host: "localhost", key: key, subprotocol: "rex.data.terminal.v1"
    ), encoding: .utf8)
    #expect(request?.hasPrefix("GET /api/data HTTP/1.1\r\nHost: localhost\r\n") == true)
    #expect(request?.hasSuffix("\r\n\r\n") == true)
  }
}

@Suite("Rex handshakes and stream")
struct RexStreamTests {
  private let token = Data((1 ... 16).map(UInt8.init))

  @Test func dataHelloAndResumeLayout() throws {
    let hello = try RexDataHandshake.hello(ticket: "AAECAwQFBgcICQoLDA0ODw")
    #expect([UInt8](hello) == [0x01] + (0 ... 15).map(UInt8.init))
    #expect(throws: RexError.self) { try RexDataHandshake.hello(ticket: "short") }
    let resume = RexDataHandshake.resume(token: token, bytesReceived: 0x0102)
    #expect(resume.count == 25)
    #expect([UInt8](resume) == [0x02] + token + [0x02, 0x01, 0, 0, 0, 0, 0, 0])
  }

  @Test func parsesWelcomeAndReject() throws {
    var welcome = Data([0x81]) + token + Data([0, 0, 0])
    welcome += Data([0x60, 0xEA, 0, 0]) + Data([8, 7, 6, 5, 4, 3, 2, 1])
    #expect(welcome.count == 32)
    let reply = try RexDataHandshake.parseReply(welcome)
    #expect(reply == .welcome(.init(reconnectToken: token, resumeHoldMilliseconds: 60000,
                                    nonce: 0x0102_0304_0506_0708)))
    #expect(try RexDataHandshake.parseReply(Data([0x82, 0x01])) == .reject(reason: 1))
    #expect(throws: RexError.self) { try RexDataHandshake.parseReply(welcome.dropLast()) }
    let zeroNonce = Data([0x81]) + token + Data(count: 15)
    #expect(throws: RexError.self) { try RexDataHandshake.parseReply(zeroNonce) }
  }

  @Test func filterKeepsOnlyOwnMessagesAndForwardsEverythingElse() {
    let resize = apc(
      #"rex1;42;{"type":"resize","cols":80,"rows":24,"cell_width_px":9,"cell_height_px":18,"owner":null}"#
    )
    let forged = apc(#"rex1;7;{"type":"child_exited","exit_code":1}"#)
    let exited = apc(#"rex1;42;{"type":"child_exited","exit_code":3}"#)
    let theme = apc(#"rex1;42;{"type":"theme","foreground":"ffffff","palette":["1=ff0000"],"scheme":"dark"}"#)
    let future = apc(#"rex1;42;{"type":"from_the_future"}"#)
    let kitty = apc("Gi=1,a=q;AAAA")
    let stream = "abc" + resize + "def\u{1b}[31m" + kitty + forged + theme + future + exited + "tail"
    let expectedBytes = bytes("abcdef\u{1b}[31m" + kitty + "tail")
    let expected: [RexStreamMessage] = [
      .resize(columns: 80, rows: 24, cellWidth: 9, cellHeight: 18, owner: nil),
      .theme(RexTheme(foreground: "ffffff", background: nil, cursor: nil, palette: ["1=ff0000"], scheme: "dark")),
      .unknown(type: "from_the_future"),
      .childExited(exitCode: 3)
    ]

    var whole = RexStreamFilter(nonce: 42)
    let output = whole.consume(bytes(stream))
    #expect(output.passthrough == expectedBytes)
    #expect(output.messages == expected)

    var split = RexStreamFilter(nonce: 42)
    var passthrough = Data()
    var messages = [RexStreamMessage]()
    for byte in bytes(stream) {
      let piece = split.consume(Data([byte]))
      passthrough.append(piece.passthrough)
      messages += piece.messages
    }
    #expect(passthrough == expectedBytes)
    #expect(messages == expected)
  }

  @Test func filterPassesAbortedAndPlainEscapesThrough() {
    var filter = RexStreamFilter(nonce: 1)
    // ESC _ ... ESC [ aborts the APC; the bytes must reach the terminal intact.
    let input = bytes("\u{1b}_junk\u{1b}[0mok")
    #expect(filter.consume(input).passthrough == input)
  }

  @Test func keyEvents() throws {
    let capital = try #require(RexKeyEvent.character("A"))
    #expect(capital.key == "key_a" && capital.mods == "shift" && capital.consumedMods == "shift")
    #expect(capital.text == "A" && capital.unshiftedCodepoint == 97)
    let bang = try #require(RexKeyEvent.character("!"))
    #expect(bang.key == "digit_1" && bang.unshiftedCodepoint == 49)
    #expect(RexKeyEvent.character("\n") == .named("enter"))
    #expect(RexKeyEvent.character("é") == nil)
    let control = try #require(RexKeyEvent.ctrl("C"))
    #expect(control.json["key"]?.string == "key_c" && control.json["mods"]?.string == "ctrl")
    #expect(control.json["unshifted_codepoint"]?.int == 99 && control.json["composing"]?.bool == false)
  }
}

private final class Collector: @unchecked Sendable {
  private let lock = NSLock()
  private var storage = Data()
  func append(_ data: Data) {
    lock.lock()
    storage.append(data)
    lock.unlock()
  }

  var data: Data {
    lock.lock()
    defer { lock.unlock() }
    return storage
  }
}

@Suite("Snapshot restore")
struct RexSnapshotTests {
  private func encode(_ screen: VTScreen) throws -> Data {
    var pointer: UnsafeMutablePointer<UInt8>?
    var length = 0
    let result = ghostty_snapshot_encode_alloc(screen.terminal, nil, &pointer, &length)
    try #require(result == GHOSTTY_SUCCESS)
    defer { ghostty_free(nil, pointer, length) }
    return try Data(bytes: #require(pointer), count: length)
  }

  @Test func restoresASnapshotArrivingInSmallChunksAndReturnsTheTail() async throws {
    let source = try VTScreen(columns: 40, rows: 6)
    source.feed(bytes("hello \u{1b}[31mred\u{1b}[0m\r\nline2\r\n日本語 e\u{301}\r\n"))
    for index in 0 ..< 20 {
      source.feed(bytes("scrollback \(index)\r\n"))
    }
    source.feed(bytes("\u{1b}[2;1Hhere"))
    let before = source.frame()
    let snapshot = try encode(source)
    let tail = bytes("\u{1b}[1;1HPTY!")

    let queue = RexByteQueue()
    // Deliver the snapshot and the first live bytes in 7-byte pieces, as a socket might, while
    // the decoder reads on another thread. (`RestoredTerminal` carries a C handle and is not
    // `Sendable`, so it comes back through the continuation, not a `Task`.)
    let wire = snapshot + tail
    DispatchQueue.global().async {
      for start in stride(from: 0, to: wire.count, by: 7) {
        queue.append(wire.subdata(in: start ..< min(start + 7, wire.count)))
      }
    }
    let restored = try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<
      RestoredTerminal,
      Error
    >) in
      DispatchQueue.global().async { continuation.resume(with: Result { try RexSnapshot.restore(from: queue) }) }
    }
    #expect(restored.consumedBytes == snapshot.count)

    let screen = try VTScreen(adopting: restored.handle)
    #expect(screen.columns == 40 && screen.rowCount == 6)
    #expect(screen.frame().plainText == before.plainText)

    let collected = Collector()
    queue.goLive(consumed: restored.consumedBytes, onData: { collected.append($0) }, onClose: { _ in })
    #expect(collected.data == tail)
    queue.append(bytes("more"))
    #expect(collected.data == tail + bytes("more"))

    screen.feed(tail)
    #expect(screen.frame().plainText.hasPrefix("PTY!"))
  }

  @Test func truncatedSnapshotFailsInsteadOfHanging() async throws {
    let source = try VTScreen(columns: 20, rows: 3)
    source.feed(bytes("abc"))
    let snapshot = try encode(source)
    let queue = RexByteQueue()
    queue.append(snapshot.prefix(snapshot.count / 2))
    queue.close(nil)
    await #expect(throws: RexError.self) { try RexSnapshot.restore(from: queue) }
  }
}

@Suite("Live Rex server (opt-in)")
struct RexLiveServerTests {
  /// REX_INTEGRATION=1 attaches read-only to the first session on the local server
  /// (REX_SOCKET overrides the socket path, REX_SESSION selects a session by label).
  @Test(.enabled(if: ProcessInfo.processInfo.environment["REX_INTEGRATION"] == "1"))
  func attachesAndRestoresTheScreen() async throws {
    let environment = ProcessInfo.processInfo.environment
    let session = RexRemoteSession(
      socketPath: environment["REX_SOCKET"] ?? RexAPI.defaultSocketPath,
      target: RexTarget(sessionLabel: environment["REX_SESSION"]),
      clientName: "swift-terminal-tests"
    )
    let attachment = try await session.connect()
    defer { session.close() }
    #expect((RexAPI.minimumRevision ... RexAPI.revision).contains(attachment.apiRevision))
    #expect(attachment.columns > 0 && attachment.rows > 0)
    let view = try #require(session.currentView())
    #expect(view.sessionID == attachment.sessionID)
    #expect(view.block(attachment.blockID)?.isTerminal == true)
    let frame = try #require(session.currentFrame())
    #expect(frame.rows.count == attachment.rows)
    #expect(frame.columns == attachment.columns)
  }

  /// A client pinned to revision 12 still negotiates and gets answers (pre-event_dropped servers).
  @Test(.enabled(if: ProcessInfo.processInfo.environment["REX_INTEGRATION"] == "1"))
  func revision12StillNegotiates() async throws {
    let environment = ProcessInfo.processInfo.environment
    let control = try await RexControlClient.connect(
      socketPath: environment["REX_SOCKET"] ?? RexAPI.defaultSocketPath, apiRevision: 12
    )
    defer { Task { await control.close() } }
    #expect(await control.apiRevision == 12)
    let list = try await control.call("session.list")
    #expect(list["sessions"]?.array != nil)
  }
}
