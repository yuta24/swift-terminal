import Foundation
import Synchronization
@testable import TerminalSession
import Testing

/// OSC 52 in a Rex pane, against `RexMockServer`: the mirror's writes reach this Mac's
/// clipboard by the local policy, and reads are not answered (the reply would not reach the
/// program).
@Suite("Rex clipboard")
struct RexClipboardTests {
  @Test func mirrorCopiesWritesAndTakesNoReads() async throws {
    let server = try RexMockServer()
    defer { server.stop() }
    let write = "\u{1b}]52;c;\(Data("remote copy".utf8).base64EncodedString())\u{7}"
    server.setData { connection in
      connection.upgrade()
      guard connection.readHandshake() != nil else { return }
      connection.welcome()
      connection.sendSnapshot()
      connection.send(Data("\u{1b}]52;c;?\u{7}\(write)".utf8))
      connection.waitUntilClosed()
    }
    let (session, link) = sharedLinkPane(server)
    defer {
      session.close()
      link.close()
    }
    let copied = Mutex<[String]>([])
    let asked = Mutex(0)
    let clipboard = SessionClipboard(settings: ClipboardSettings(read: .allow, write: .allow)) { _, responder in
      asked.withLock { $0 += 1 }
      responder.reply(.text("local secret"))
    }
    try session.start(receive: { event in
      if case let .clipboard(text) = event { copied.withLock { $0.append(text) } }
    }, clipboard: clipboard)
    #expect(await eventually { copied.withLock { $0 } == ["remote copy"] })
    #expect(asked.withLock { $0 } == 0)
    #expect(session.diagnostics()["dropped_reply"] == nil)
  }

  /// `clipboard-write = ask` does not hold the pane's actor: it keeps serving while the question
  /// is open, and the write reaches the clipboard once allowed.
  @Test func askedWriteDoesNotBlockTheActor() async throws {
    let server = try RexMockServer()
    defer { server.stop() }
    let write = "\u{1b}]52;c;\(Data("asked".utf8).base64EncodedString())\u{7}"
    server.setData { connection in
      connection.upgrade()
      guard connection.readHandshake() != nil else { return }
      connection.welcome()
      connection.sendSnapshot()
      connection.send(Data("\(write)AFTER".utf8))
      connection.waitUntilClosed()
    }
    let (session, link) = sharedLinkPane(server)
    defer {
      session.close()
      link.close()
    }
    let copied = Mutex<[String]>([])
    let responders = Mutex<[ClipboardResponder]>([])
    let clipboard = SessionClipboard(settings: ClipboardSettings(write: .ask)) { _, responder in
      responders.withLock { $0.append(responder) }
    }
    try session.start(receive: { event in
      if case let .clipboard(text) = event { copied.withLock { $0.append(text) } }
    }, clipboard: clipboard)
    #expect(await eventually { responders.withLock { $0.count } == 1 })
    // The actor still answers while the question is open.
    #expect(await session.waitForFrame(timeout: 5) { $0.plainText.contains("AFTER") } != nil)
    #expect(copied.withLock { $0 }.isEmpty)
    try #require(responders.withLock { $0.first }).reply(.allowed)
    #expect(await eventually { copied.withLock { $0 } == ["asked"] })
  }
}
