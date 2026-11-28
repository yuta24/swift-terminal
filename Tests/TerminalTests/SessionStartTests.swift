import Foundation
import Synchronization
@testable import TerminalSession
import Testing

/// A second `start` must not wait on the session's queue: the queue may be waiting on a
/// clipboard read that the caller's thread (main, in the app) would answer.
@Suite("Session start once")
struct SessionStartTests {
  private func isInvalid(_ error: any Error) -> Bool {
    (error as? POSIXError)?.code == .EINVAL
  }

  @Test func aSecondStartWhileAReadWaitsThrowsAtOnce() throws {
    let asked = DispatchSemaphore(value: 0)
    // Never answered: without the check the second start waits out the 3-second timeout.
    let clipboard = SessionClipboard(settings: ClipboardSettings(read: .ask),
                                     handler: { _, _ in asked.signal() }, timeout: 3)
    let session = PTYSession(configuration: SessionConfiguration(
      shell: "/bin/sh", arguments: ["sh", "-c", "printf '\\033]52;c;?\\007'; exec sleep 30"],
      environment: ["PATH": "/usr/bin:/bin"]
    ))
    defer { session.close() }
    try session.start(receive: { _ in }, clipboard: clipboard)
    #expect(asked.wait(timeout: .now() + 5) == .success)
    let started = Date()
    #expect { try session.start(receive: { _ in }, clipboard: clipboard) } throws: { isInvalid($0) }
    #expect(Date().timeIntervalSince(started) < 1)
  }

  @Test func aStartAfterCloseThrowsAtOnce() {
    let session = PTYSession(configuration: SessionConfiguration(
      shell: "/bin/sh", arguments: ["sh", "-c", "exit 0"], environment: ["PATH": "/usr/bin:/bin"]
    ))
    session.close()
    let started = Date()
    #expect { try session.start { _ in } } throws: { isInvalid($0) }
    #expect(Date().timeIntervalSince(started) < 1)
  }
}

/// Rex panes: `start` never waits, and a second one does not replace the first one's clipboard
/// handler.
@Suite("Rex start once")
struct RexStartTests {
  @Test func aSecondStartKeepsTheFirstClipboardHandler() async throws {
    let server = try RexMockServer()
    defer { server.stop() }
    let release = MockGate()
    let write = "\u{1b}]52;c;\(Data("first".utf8).base64EncodedString())\u{7}"
    server.setData { connection in
      connection.upgrade()
      guard connection.readHandshake() != nil else { return }
      connection.welcome()
      connection.sendSnapshot()
      release.wait()
      connection.send(Data(write.utf8))
      connection.waitUntilClosed()
    }
    let (session, link) = sharedLinkPane(server)
    defer {
      session.close()
      link.close()
    }
    let askedBy = Mutex<[String]>([])
    func clipboard(_ name: String) -> SessionClipboard {
      SessionClipboard(settings: ClipboardSettings(write: .ask)) { _, responder in
        askedBy.withLock { $0.append(name) }
        responder.reply(.denied)
      }
    }
    let errors = Mutex<[String]>([])
    try session.start(receive: { _ in }, clipboard: clipboard("first"))
    let started = Date()
    try session.start(receive: { event in
      if case let .error(message) = event { errors.withLock { $0.append(message) } }
    }, clipboard: clipboard("second"))
    #expect(Date().timeIntervalSince(started) < 1)
    #expect(await eventually { !errors.withLock { $0 }.isEmpty })
    release.open()
    #expect(await eventually { askedBy.withLock { $0 } == ["first"] })
  }
}
