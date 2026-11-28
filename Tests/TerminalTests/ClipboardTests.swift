import Foundation
import Synchronization
@testable import Terminal
@testable import TerminalSession
import Testing

/// Records clipboard requests from the session's thread.
private final class ClipboardRecorder: Sendable {
  private let state = Mutex<(requests: [ClipboardRequest], responders: [ClipboardResponder])>(([], []))

  var requests: [ClipboardRequest] {
    state.withLock(\.requests)
  }

  var responders: [ClipboardResponder] {
    state.withLock(\.responders)
  }

  /// A handler that answers every request with `reply` (nil: never answers).
  func handler(_ reply: ClipboardReply?) -> ClipboardHandler {
    { request, responder in
      self.state.withLock {
        $0.requests.append(request)
        $0.responders.append(responder)
      }
      if let reply { responder.reply(reply) }
    }
  }
}

/// A `Mutex` that closures can share.
private final class Locked<Value: Sendable>: Sendable {
  private let mutex: Mutex<Value>

  init(_ value: Value) {
    mutex = Mutex(value)
  }

  func withLock<Result: Sendable>(_ body: (inout Value) -> Result) -> Result {
    mutex.withLock { body(&$0) }
  }
}

private func osc52(_ payload: String, terminator: String = "\u{7}") -> Data {
  Data("\u{1b}]52;c;\(payload)\(terminator)".utf8)
}

private func base64(_ text: String) -> String {
  Data(text.utf8).base64EncodedString()
}

/// A screen with `settings` and `handler`, recording clipboard events and PTY replies.
private final class Harness {
  let screen: VTScreen
  var copied: [String] = []
  var replies = Data()
  /// Writes the person allowed later (`ask`), from the answering thread.
  let confirmed = Locked<[String]>([])

  init(_ settings: ClipboardSettings, handler: ClipboardHandler? = nil, timeout: TimeInterval = 5) throws {
    screen = try VTScreen()
    screen.clipboard = ClipboardGate(SessionClipboard(settings: settings, handler: handler, timeout: timeout))
    screen.deliverConfirmedClipboard = { [confirmed] text in confirmed.withLock { $0.append(text) } }
    screen.receive = { [unowned self] event in
      if case let .clipboard(text) = event { copied.append(text) }
    }
    screen.write = { [unowned self] in replies.append($0) }
  }

  var reply: String {
    String(bytes: replies, encoding: .utf8) ?? "<not UTF-8>"
  }
}

@Suite("OSC 52 clipboard")
struct ClipboardTests {
  // MARK: Writes

  @Test func writeAllowedReachesTheUIWithoutAsking() throws {
    let recorder = ClipboardRecorder()
    let harness = try Harness(ClipboardSettings(write: .allow), handler: recorder.handler(.denied))
    harness.screen.feed(osc52(base64("copied over ssh 日本語")))
    #expect(harness.copied == ["copied over ssh 日本語"])
    #expect(recorder.requests.isEmpty)
    #expect(harness.replies.isEmpty)
  }

  @Test func writeDeniedNeverReachesTheUI() throws {
    let recorder = ClipboardRecorder()
    let harness = try Harness(ClipboardSettings(write: .deny), handler: recorder.handler(.allowed))
    harness.screen.feed(osc52(base64("secret")))
    #expect(harness.copied.isEmpty)
    #expect(recorder.requests.isEmpty)
  }

  @Test func writeClearsAndIgnoresOtherClipboards() throws {
    let harness = try Harness(ClipboardSettings(write: .allow))
    // An empty kind is the standard clipboard; an empty payload asks to clear it.
    harness.screen.feed(Data("\u{1b}]52;;\(base64("plain"))\u{7}".utf8))
    harness.screen.feed(osc52(""))
    // Selection and primary are not the macOS clipboard.
    harness.screen.feed(Data("\u{1b}]52;s;\(base64("sel"))\u{7}\u{1b}]52;p;\(base64("pri"))\u{7}".utf8))
    #expect(harness.copied == ["plain", ""])
  }

  @Test func writeTextMIMETypes() {
    #expect(VTScreen.isTextMIME("text/plain"))
    #expect(VTScreen.isTextMIME("text/plain;charset=utf-8"))
    #expect(VTScreen.isTextMIME("UTF8_STRING"))
    #expect(!VTScreen.isTextMIME("image/png"))
    #expect(!VTScreen.isTextMIME("text/html"))
  }

  // MARK: Reads

  @Test func readAllowedReturnsTheUIText() throws {
    let recorder = ClipboardRecorder()
    let harness = try Harness(ClipboardSettings(read: .allow), handler: recorder.handler(.text("pasted")))
    harness.screen.feed(osc52("?"))
    #expect(recorder.requests == [.read(confirm: false)])
    #expect(harness.reply == "\u{1b}]52;c;\(base64("pasted"))\u{7}")
  }

  @Test func readDeniedAnswersEmpty() throws {
    let recorder = ClipboardRecorder()
    let harness = try Harness(ClipboardSettings(read: .deny), handler: recorder.handler(.text("pasted")))
    harness.screen.feed(osc52("?", terminator: "\u{1b}\\"))
    #expect(recorder.requests.isEmpty)
    #expect(harness.reply == "\u{1b}]52;c;\u{1b}\\")
  }

  @Test func readAskFollowsTheHandler() throws {
    let allowing = ClipboardRecorder()
    let allowed = try Harness(ClipboardSettings(read: .ask), handler: allowing.handler(.text("ok")))
    allowed.screen.feed(osc52("?"))
    #expect(allowing.requests == [.read(confirm: true)])
    #expect(allowed.reply == "\u{1b}]52;c;\(base64("ok"))\u{7}")

    let denying = ClipboardRecorder()
    let denied = try Harness(ClipboardSettings(read: .ask), handler: denying.handler(.denied))
    denied.screen.feed(osc52("?"))
    #expect(denying.requests == [.read(confirm: true)])
    #expect(denied.reply == "\u{1b}]52;c;\u{7}")
  }

  @Test func readWithoutHandlerIsDenied() throws {
    let harness = try Harness(ClipboardSettings(read: .allow))
    harness.screen.feed(osc52("?"))
    #expect(harness.reply == "\u{1b}]52;c;\u{7}")
  }

  @Test func readTimesOutDenied() throws {
    let recorder = ClipboardRecorder()
    let harness = try Harness(ClipboardSettings(read: .ask), handler: recorder.handler(nil), timeout: 0.2)
    let started = Date()
    harness.screen.feed(osc52("?"))
    #expect(Date().timeIntervalSince(started) < 3)
    #expect(harness.reply == "\u{1b}]52;c;\u{7}")
    let responder = try #require(recorder.responders.first)
    #expect(responder.isFinished)
    // A late answer is ignored, and a prompt still up learns that it is over.
    responder.reply(.text("late"))
    let dismissed = Mutex(false)
    responder.onFinish { dismissed.withLock { $0 = true } }
    #expect(dismissed.withLock { $0 })
  }

  @Test func closingDeniesTheWaitingRead() throws {
    let recorder = ClipboardRecorder()
    let harness = try Harness(ClipboardSettings(read: .ask), handler: recorder.handler(nil), timeout: 30)
    let gate = harness.screen.clipboard
    let dismissed = Mutex(false)
    DispatchQueue.global().asyncAfter(deadline: .now() + 0.2) {
      recorder.responders.first?.onFinish { dismissed.withLock { $0 = true } }
      gate.close()
    }
    let started = Date()
    harness.screen.feed(osc52("?"))
    #expect(Date().timeIntervalSince(started) < 5)
    #expect(harness.reply == "\u{1b}]52;c;\u{7}")
    #expect(dismissed.withLock { $0 })
    // Closed: later requests are denied without asking.
    harness.screen.feed(osc52("?"))
    #expect(recorder.requests.count == 1)
  }

  @Test func rexMirrorTakesNoReadsButWrites() throws {
    let recorder = ClipboardRecorder()
    let harness = try Harness(ClipboardSettings(read: .allow, write: .allow), handler: recorder.handler(.text("x")))
    harness.screen.setAnswersClipboardReads(false)
    harness.screen.feed(osc52("?"))
    #expect(recorder.requests.isEmpty)
    #expect(harness.replies.isEmpty)
    harness.screen.feed(osc52(base64("from server")))
    #expect(harness.copied == ["from server"])
  }

  @Test func configureChangesThePolicy() throws {
    let harness = try Harness(ClipboardSettings(write: .allow))
    harness.screen.clipboard.configure(ClipboardSettings(write: .deny))
    harness.screen.feed(osc52(base64("after reload")))
    #expect(harness.copied.isEmpty)
  }

  // MARK: Settings

  @MainActor @Test func configKeysAreRead() {
    let app = GhosttyApp.shared
    let saved = app.clipboard
    defer { app.clipboard = saved }
    app.clipboard = ClipboardSettings()
    #expect(app.clipboard == ClipboardSettings(read: .ask, write: .allow))
    app.parse("clipboard-read = allow\nclipboard-write=deny\n", themeDirectories: [])
    #expect(app.clipboard == ClipboardSettings(read: .allow, write: .deny))
    app.parse("clipboard-read = sometimes\n# clipboard-write = allow\nclipboard-write = ask", themeDirectories: [])
    #expect(app.clipboard == ClipboardSettings(read: .allow, write: .ask))
  }
}

/// Session events from the session's queue, waited on from the test.
private final class PTYEvents: Sendable {
  private let events = Mutex<[SessionEvent]>([])

  func append(_ event: SessionEvent) {
    events.withLock { $0.append(event) }
  }

  func wait(timeout: TimeInterval = 5, until predicate: ([SessionEvent]) -> Bool) -> Bool {
    let deadline = Date().addingTimeInterval(timeout)
    while Date() < deadline {
      if predicate(events.withLock { $0 }) { return true }
      Thread.sleep(forTimeInterval: 0.02)
    }
    return predicate(events.withLock { $0 })
  }
}

@Suite("OSC 52 through a PTY")
struct ClipboardPTYTests {
  /// Runs a bash script that asks for the clipboard and prints the payload of the answer.
  private func readThroughPTY(_ clipboard: SessionClipboard) throws -> String? {
    let events = PTYEvents()
    let script = "stty -echo -icanon min 1; printf '\\033]52;c;?\\007'; IFS= read -r -d $'\\a' reply; "
      + "printf 'GOT[%s]END' \"${reply#*;c;}\"; exit 0"
    let session = PTYSession(configuration: SessionConfiguration(
      shell: "/bin/bash", arguments: ["bash", "--noprofile", "--norc", "-c", script],
      workingDirectory: "/tmp", environment: ["PATH": "/usr/bin:/bin"]
    ))
    defer { session.close() }
    try session.start(receive: { events.append($0) }, clipboard: clipboard)
    var payload: String?
    _ = events.wait { events in
      for case let .frame(frame) in events {
        let text = frame.rows.map { $0.map(\.text).joined() }.joined()
        if let start = text.range(of: "GOT["), let end = text.range(
          of: "]END",
          range: start.upperBound ..< text.endIndex
        ) {
          payload = String(text[start.upperBound ..< end.lowerBound])
          return true
        }
      }
      return false
    }
    return payload
  }

  @Test func allowedReadAnswersThePTY() throws {
    let clipboard = SessionClipboard(settings: ClipboardSettings(read: .ask)) { request, responder in
      #expect(request == .read(confirm: true))
      // Answer later from another thread, as the UI does from main.
      DispatchQueue.global().asyncAfter(deadline: .now() + 0.1) { responder.reply(.text("from mac")) }
    }
    #expect(try readThroughPTY(clipboard) == base64("from mac"))
  }

  @Test func deniedReadAnswersEmpty() throws {
    let clipboard = SessionClipboard(settings: ClipboardSettings(read: .deny)) { _, responder in
      responder.reply(.text("leaked"))
    }
    #expect(try readThroughPTY(clipboard)?.isEmpty == true)
  }

  @Test func writeAskKeepsOutputGoingAndCopiesOnceAllowed() throws {
    let responders = Mutex<[ClipboardResponder]>([])
    let clipboard = SessionClipboard(settings: ClipboardSettings(write: .ask)) { request, responder in
      #expect(request == .write("over ssh"))
      responders.withLock { $0.append(responder) }
    }
    let script = "printf '\\033]52;c;\(base64("over ssh"))\\007'; printf AFTER; exec sleep 30"
    let session = PTYSession(configuration: SessionConfiguration(
      shell: "/bin/sh", arguments: ["sh", "-c", script], environment: ["PATH": "/usr/bin:/bin"]
    ))
    defer { session.close() }
    let events = PTYEvents()
    try session.start(receive: { events.append($0) }, clipboard: clipboard)
    // Output after the write shows while the question is still open.
    #expect(events.wait { events in
      events.contains {
        guard case let .frame(frame) = $0 else { return false }
        return frame.rows.first?.map(\.text).joined().hasPrefix("AFTER") == true
      }
    })
    #expect(!events.wait(timeout: 0.1) { events in
      events.contains { if case .clipboard = $0 { true } else { false } }
    })
    try #require(responders.withLock { $0.first }).reply(.allowed)
    #expect(events.wait { events in
      events.contains { if case .clipboard("over ssh") = $0 { true } else { false } }
    })
  }

  @Test func closeWhileAskingDoesNotHang() throws {
    let asked = DispatchSemaphore(value: 0)
    let clipboard = SessionClipboard(settings: ClipboardSettings(read: .ask), handler: { _, _ in asked.signal() },
                                     timeout: 60)
    let session = PTYSession(configuration: SessionConfiguration(
      shell: "/bin/sh", arguments: ["sh", "-c", "printf '\\033]52;c;?\\007'; exec sleep 30"],
      environment: ["PATH": "/usr/bin:/bin"]
    ))
    let events = PTYEvents()
    try session.start(receive: { events.append($0) }, clipboard: clipboard)
    #expect(asked.wait(timeout: .now() + 5) == .success)
    session.close()
    // The queue was waiting on the answer; closing denies it and the child is reaped.
    #expect(events.wait { events in events.contains { if case .exited = $0 { true } else { false } } })
  }
}

/// `clipboard-write = ask`: answered at once, asked without waiting, one question per pane.
@Suite("OSC 52 write confirmation")
struct ClipboardWriteAskTests {
  @Test func writeAskDoesNotStopTheStream() throws {
    let recorder = ClipboardRecorder()
    // Never answered, and a long timeout: the stream must not wait for it.
    let harness = try Harness(ClipboardSettings(write: .ask), handler: recorder.handler(nil), timeout: 30)
    let started = Date()
    harness.screen.feed(osc52(base64("later")) + Data("AFTER".utf8))
    #expect(Date().timeIntervalSince(started) < 1)
    #expect(recorder.requests == [.write("later")])
    #expect(harness.screen.frame().rows[0].map(\.text).joined().hasPrefix("AFTER"))
    #expect(harness.copied.isEmpty)
    #expect(harness.confirmed.withLock { $0 }.isEmpty)
    #expect(recorder.responders.first?.isFinished == false)
  }

  @Test func writeAskAllowedLaterReachesTheUI() throws {
    let recorder = ClipboardRecorder()
    let harness = try Harness(ClipboardSettings(write: .ask), handler: recorder.handler(nil))
    harness.screen.feed(osc52(base64("yes")))
    let responder = try #require(recorder.responders.first)
    let answered = DispatchSemaphore(value: 0)
    DispatchQueue.global().async {
      responder.reply(.allowed)
      answered.signal()
    }
    #expect(answered.wait(timeout: .now() + 5) == .success)
    #expect(harness.confirmed.withLock { $0 } == ["yes"])
    #expect(responder.isFinished)
    // Only through the owner's hop, never synchronously from the feed.
    #expect(harness.copied.isEmpty)
  }

  @Test func writeAskDeniedNeverReachesTheUI() throws {
    let recorder = ClipboardRecorder()
    let harness = try Harness(ClipboardSettings(write: .ask), handler: recorder.handler(.denied))
    harness.screen.feed(osc52(base64("no")))
    #expect(recorder.requests == [.write("no")])
    #expect(harness.confirmed.withLock { $0 }.isEmpty)
    #expect(harness.copied.isEmpty)

    let none = try Harness(ClipboardSettings(write: .ask))
    none.screen.feed(osc52(base64("nobody")))
    #expect(none.confirmed.withLock { $0 }.isEmpty)
    #expect(none.copied.isEmpty)
  }

  @Test func aNewerWriteDeniesTheOpenConfirmation() throws {
    let recorder = ClipboardRecorder()
    let harness = try Harness(ClipboardSettings(write: .ask), handler: recorder.handler(nil))
    harness.screen.feed(osc52(base64("first")))
    let first = try #require(recorder.responders.first)
    let dismissed = Mutex(false)
    first.onFinish { dismissed.withLock { $0 = true } }
    harness.screen.feed(osc52(base64("second")))
    #expect(recorder.requests == [.write("first"), .write("second")])
    // The first prompt is denied and taken down; allowing it now changes nothing.
    #expect(first.isFinished)
    #expect(dismissed.withLock { $0 })
    first.reply(.allowed)
    let second = try #require(recorder.responders.last)
    #expect(!second.isFinished)
    second.reply(.allowed)
    #expect(harness.confirmed.withLock { $0 } == ["second"])
    // Answered: the next write is the only one open, and the answered one stays as it was.
    harness.screen.feed(osc52(base64("third")))
    #expect(recorder.responders.count == 3)
    #expect(!(recorder.responders.last?.isFinished ?? true))
  }

  @Test func closingDeniesTheOpenWriteConfirmation() throws {
    let recorder = ClipboardRecorder()
    let harness = try Harness(ClipboardSettings(write: .ask), handler: recorder.handler(nil))
    harness.screen.feed(osc52(base64("pending")))
    let responder = try #require(recorder.responders.first)
    harness.screen.clipboard.close()
    #expect(responder.isFinished)
    responder.reply(.allowed)
    #expect(harness.confirmed.withLock { $0 }.isEmpty)
  }
}
