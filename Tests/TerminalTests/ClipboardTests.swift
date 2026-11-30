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

/// libghostty-vt waits synchronously for a read. Keep that wait off Swift Testing's executor.
func onClipboardThread<Output: Sendable>(_ operation: @escaping @Sendable () throws -> Output) async throws -> Output {
  try await withCheckedThrowingContinuation { continuation in
    Thread.detachNewThread {
      continuation.resume(with: Result { try operation() })
    }
  }
}

/// Runs the read and its pending action on separate threads, outside Swift Testing's executor.
func withPendingClipboardRead<Result: Sendable>(
  _ settings: ClipboardSettings, timeout: TimeInterval,
  read: @escaping @Sendable (ClipboardGate) throws -> Result,
  act: @escaping @Sendable (ClipboardGate, ClipboardResponder) -> Void
) async throws -> Result {
  let requests = Mutex((responders: [ClipboardResponder](), wasPending: false))
  let action = DispatchGroup()
  let gate = ClipboardGate()
  gate.configure(SessionClipboard(settings: settings, handler: { [weak gate] _, responder in
    let first = requests.withLock { state in
      state.responders.append(responder)
      return state.responders.count == 1
    }
    guard first, let gate else { return }
    // The gate has registered the responder by the time it calls this handler.
    action.enter()
    Thread.detachNewThread {
      defer { action.leave() }
      let wasPending = !responder.isFinished
      act(gate, responder)
      requests.withLock { $0.wasPending = wasPending }
    }
  }, timeout: timeout))
  let output = try await onClipboardThread {
    defer { action.wait() }
    return try read(gate)
  }
  let (responders, wasPending) = requests.withLock { $0 }
  let responder = try #require(responders.first)
  #expect(wasPending)
  #expect(responder.isFinished)
  #expect(responders.count == 1)
  return output
}

/// A screen with `settings` and `handler`, recording clipboard events and PTY replies.
private final class Harness {
  let screen: VTScreen
  var copied: [String] = []
  var replies = Data()
  /// Writes the person allowed later (`ask`), from the answering thread.
  let confirmed = Locked<[String]>([])

  convenience init(_ settings: ClipboardSettings, handler: ClipboardHandler? = nil, timeout: TimeInterval = 5) throws {
    try self.init(ClipboardGate(SessionClipboard(settings: settings, handler: handler, timeout: timeout)))
  }

  init(_ gate: ClipboardGate) throws {
    screen = try VTScreen()
    screen.clipboard = gate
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

  @Test func readTimesOutDenied() async throws {
    let recorder = ClipboardRecorder()
    let (reply, elapsed) = try await onClipboardThread {
      let harness = try Harness(ClipboardSettings(read: .ask), handler: recorder.handler(nil), timeout: 0.2)
      let started = ContinuousClock.now
      harness.screen.feed(osc52("?"))
      return (harness.reply, started.duration(to: .now))
    }
    #expect(elapsed < .seconds(3))
    #expect(reply == "\u{1b}]52;c;\u{7}")
    let responder = try #require(recorder.responders.first)
    #expect(responder.isFinished)
    // A late answer is ignored, and a prompt still up learns that it is over.
    responder.reply(.text("late"))
    let dismissed = Mutex(false)
    responder.onFinish { dismissed.withLock { $0 = true } }
    #expect(dismissed.withLock { $0 })
  }

  @Test func closingDeniesTheWaitingRead() async throws {
    let dismissed = Mutex(false)
    let (reply, elapsed) = try await withPendingClipboardRead(ClipboardSettings(read: .ask), timeout: 30) { gate in
      let harness = try Harness(gate)
      let started = ContinuousClock.now
      harness.screen.feed(osc52("?"))
      let result = (harness.reply, started.duration(to: .now))
      // The closed gate denies later reads without creating a second responder.
      harness.screen.feed(osc52("?"))
      return result
    } act: { gate, responder in
      responder.onFinish { dismissed.withLock { $0 = true } }
      gate.close()
    }
    #expect(elapsed < .seconds(5))
    #expect(reply == "\u{1b}]52;c;\u{7}")
    #expect(dismissed.withLock { $0 })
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

  func wait(timeout: Duration = .seconds(5), until predicate: ([SessionEvent]) -> Bool) async -> Bool {
    await eventually(timeout: timeout) {
      predicate(events.withLock { $0 })
    }
  }
}

@Suite("OSC 52 through a PTY")
struct ClipboardPTYTests {
  /// Runs a bash script that asks for the clipboard and prints the payload of the answer.
  private func readThroughPTY(_ clipboard: SessionClipboard) async throws -> String? {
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
    _ = await events.wait { events in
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

  @Test func allowedReadAnswersThePTY() async throws {
    let clipboard = SessionClipboard(settings: ClipboardSettings(read: .ask)) { request, responder in
      #expect(request == .read(confirm: true))
      Thread.detachNewThread { responder.reply(.text("from mac")) }
    }
    #expect(try await readThroughPTY(clipboard) == base64("from mac"))
  }

  @Test func deniedReadAnswersEmpty() async throws {
    let clipboard = SessionClipboard(settings: ClipboardSettings(read: .deny)) { _, responder in
      responder.reply(.text("leaked"))
    }
    #expect(try await readThroughPTY(clipboard)?.isEmpty == true)
  }

  @Test func writeAskKeepsOutputGoingAndCopiesOnceAllowed() async throws {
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
    #expect(await events.wait { events in
      events.contains {
        guard case let .frame(frame) = $0 else { return false }
        return frame.rows.first?.map(\.text).joined().hasPrefix("AFTER") == true
      }
    })
    #expect(await !events.wait(timeout: .milliseconds(100)) { events in
      events.contains { if case .clipboard = $0 { true } else { false } }
    })
    try #require(responders.withLock { $0.first }).reply(.allowed)
    #expect(await events.wait { events in
      events.contains { if case .clipboard("over ssh") = $0 { true } else { false } }
    })
  }

  @Test func closeWhileAskingDoesNotHang() async throws {
    let asked = Mutex(false)
    let handler: ClipboardHandler = { _, _ in
      asked.withLock { $0 = true }
    }
    let clipboard = SessionClipboard(settings: ClipboardSettings(read: .ask), handler: handler, timeout: 60)
    let session = PTYSession(configuration: SessionConfiguration(
      shell: "/bin/sh", arguments: ["sh", "-c", "printf '\\033]52;c;?\\007'; exec sleep 30"],
      environment: ["PATH": "/usr/bin:/bin"]
    ))
    let events = PTYEvents()
    try session.start(receive: { events.append($0) }, clipboard: clipboard)
    #expect(await eventually(timeout: .seconds(5)) { asked.withLock { $0 } })
    session.close()
    // The queue was waiting on the answer; closing denies it and the child is reaped.
    #expect(await events.wait { events in events.contains { if case .exited = $0 { true } else { false } } })
  }
}

/// `clipboard-write = ask`: answered at once, asked without waiting, one question per pane.
@Suite("OSC 52 write confirmation")
struct ClipboardWriteAskTests {
  @Test func writeAskDoesNotStopTheStream() throws {
    let recorder = ClipboardRecorder()
    // Never answered, and a long timeout: the stream must not wait for it.
    let harness = try Harness(ClipboardSettings(write: .ask), handler: recorder.handler(nil), timeout: 30)
    let started = ContinuousClock.now
    harness.screen.feed(osc52(base64("later")) + Data("AFTER".utf8))
    #expect(started.duration(to: .now) < .seconds(1))
    #expect(recorder.requests == [.write("later")])
    #expect(harness.screen.frame().rows[0].map(\.text).joined().hasPrefix("AFTER"))
    #expect(harness.copied.isEmpty)
    #expect(harness.confirmed.withLock { $0 }.isEmpty)
    #expect(recorder.responders.first?.isFinished == false)
  }

  @Test func writeAskAllowedLaterReachesTheUI() async throws {
    let recorder = ClipboardRecorder()
    let harness = try Harness(ClipboardSettings(write: .ask), handler: recorder.handler(nil))
    harness.screen.feed(osc52(base64("yes")))
    let responder = try #require(recorder.responders.first)
    #expect(!responder.isFinished)
    #expect(harness.confirmed.withLock { $0 }.isEmpty)
    try await onClipboardThread { responder.reply(.allowed) }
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
