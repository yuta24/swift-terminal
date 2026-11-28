import AppKit
import Foundation
import Synchronization
@testable import Terminal
@testable import TerminalSession
import Testing

// Follow-ups from the OSC 52 review: a stricter policy reaches requests already asked, themes
// cannot change the clipboard policy, a question ends when its view leaves the window, panes
// the person cannot see are not asked about, and an answer after a timeout is discarded.

/// Shared between the test and the session's thread.
final class Shared<Value: Sendable>: Sendable {
  private let mutex: Mutex<Value>

  init(_ value: Value) {
    mutex = Mutex(value)
  }

  var value: Value {
    mutex.withLock { $0 }
  }

  func set(_ value: Value) {
    mutex.withLock { $0 = value }
  }

  func update(_ body: (inout Value) -> Void) {
    mutex.withLock { body(&$0) }
  }
}

private func osc52Read() -> Data {
  Data("\u{1b}]52;c;?\u{7}".utf8)
}

private struct ReadResult {
  var reply: String
  var seconds: Double
  var finished: Bool
}

@Suite("OSC 52 policy changes")
struct ClipboardPolicyChangeTests {
  /// Feeds a read to a screen whose handler never answers, changes the policy from another
  /// thread once the read is asked, and returns the PTY reply, how long the feed took, and
  /// whether the request ended.
  private func readWhileChanging(from start: ClipboardSettings, to change: ClipboardSettings,
                                 answer: ClipboardReply? = nil) throws -> ReadResult {
    let responders = Shared<[ClipboardResponder]>([])
    let gate = ClipboardGate(SessionClipboard(settings: start, handler: { _, responder in
      responders.update { $0.append(responder) }
    }, timeout: 3))
    let screen = try VTScreen()
    screen.clipboard = gate
    var replies = Data()
    screen.write = { replies.append($0) }
    DispatchQueue.global().asyncAfter(deadline: .now() + 0.2) {
      gate.configure(change)
      if let answer {
        DispatchQueue.global().asyncAfter(deadline: .now() + 0.1) { responders.value.first?.reply(answer) }
      }
    }
    let started = Date()
    screen.feed(osc52Read())
    let seconds = Date().timeIntervalSince(started)
    return ReadResult(reply: String(bytes: replies, encoding: .utf8) ?? "", seconds: seconds,
                      finished: responders.value.first?.isFinished ?? false)
  }

  @Test func askToDenyDeniesTheWaitingRead() throws {
    let result = try readWhileChanging(from: ClipboardSettings(read: .ask), to: ClipboardSettings(read: .deny))
    // Denied at the change, long before the 3-second timeout.
    #expect(result.seconds < 1.5)
    #expect(result.reply == "\u{1b}]52;c;\u{7}")
    #expect(result.finished)
  }

  @Test func allowToAskDeniesAReadThatWasNotAsked() throws {
    let result = try readWhileChanging(from: ClipboardSettings(read: .allow), to: ClipboardSettings(read: .ask))
    #expect(result.seconds < 1.5)
    #expect(result.reply == "\u{1b}]52;c;\u{7}")
  }

  @Test func allowToDenyDeniesTheWaitingRead() throws {
    let result = try readWhileChanging(from: ClipboardSettings(read: .allow), to: ClipboardSettings(read: .deny))
    #expect(result.seconds < 1.5)
    #expect(result.reply == "\u{1b}]52;c;\u{7}")
  }

  @Test func aLooserPolicyKeepsTheQuestion() throws {
    let result = try readWhileChanging(from: ClipboardSettings(read: .ask), to: ClipboardSettings(read: .allow),
                                       answer: .text("still asked"))
    #expect(result.reply == "\u{1b}]52;c;\(Data("still asked".utf8).base64EncodedString())\u{7}")
  }

  /// Feeds a read whose handler runs `body` with the gate and the responder, and returns the
  /// PTY reply.
  private func read(_ settings: ClipboardSettings,
                    _ body: @escaping @Sendable (ClipboardGate, ClipboardResponder) -> Void) throws -> String {
    let gate = Shared<ClipboardGate?>(nil)
    let screen = try VTScreen()
    screen.clipboard = ClipboardGate(SessionClipboard(settings: settings, handler: { _, responder in
      if let gate = gate.value { body(gate, responder) }
    }))
    gate.set(screen.clipboard)
    var replies = Data()
    screen.write = { replies.append($0) }
    screen.feed(osc52Read())
    return String(bytes: replies, encoding: .utf8) ?? ""
  }

  /// What the UI checks right before reading the clipboard: a reload in between is seen.
  @Test func theResponderSeesTheCurrentPolicy() throws {
    let seen = Shared<[Bool]>([])
    let reply = try read(ClipboardSettings(read: .allow)) { gate, responder in
      seen.update { $0.append(responder.isStillPermitted) }
      gate.configure(ClipboardSettings(read: .ask))
      seen.update { $0.append(responder.isStillPermitted) }
      responder.reply(.text("read anyway"))
    }
    #expect(seen.value == [true, false])
    #expect(reply == "\u{1b}]52;c;\u{7}")
  }

  /// An answer stored just before the policy got stricter is not given to the program.
  @Test func anAnswerBeforeAStricterPolicyIsDropped() throws {
    let reply = try read(ClipboardSettings(read: .ask)) { gate, responder in
      responder.reply(.text("secret"))
      gate.configure(ClipboardSettings(read: .deny))
    }
    #expect(reply == "\u{1b}]52;c;\u{7}")
  }

  /// A responder in the UI: denied by a policy reload between the question and the Allow.
  @MainActor @Test func allowAfterAStricterPolicyIsDenied() {
    let permitted = Shared(true)
    let reply = Shared<ClipboardReply?>(nil)
    let responder = ClipboardResponder(permitted: { permitted.value }, completion: { reply.set($0) })
    permitted.set(false)
    TerminalView.finishClipboardPrompt(.read(confirm: true), responder, allowed: true)
    #expect(reply.value == .denied)
  }
}

@Suite("OSC 52 timeout race")
struct ClipboardTimeoutRaceTests {
  /// The answer lands after the wait timed out but before the request ends: it is discarded.
  @Test func anAnswerRightAfterTheTimeoutIsDiscarded() {
    let responder = ClipboardResponder(afterTimeoutForTesting: { $0.reply(.text("late")) })
    #expect(responder.wait(timeout: 0.05) == .denied)
    #expect(responder.isFinished)
  }

  @Test func anAnswerInTimeIsTaken() {
    let responder = ClipboardResponder(afterTimeoutForTesting: { _ in Issue.record("timed out") })
    responder.reply(.text("on time"))
    #expect(responder.wait(timeout: 5) == .text("on time"))
  }
}

@Suite("Ghostty theme settings")
@MainActor struct ClipboardThemeTests {
  /// The user's config sets the policy, and the app's settings (`AppSettings.ghosttyConfigLines`)
  /// name a theme after it: the theme's colors apply, its other keys do not.
  @Test func aThemeCannotChangeTheClipboardPolicy() throws {
    let root = FileManager.default.temporaryDirectory
      .appendingPathComponent("swift-terminal-theme-\(UUID().uuidString)")
    let themes = root.appendingPathComponent("themes")
    try FileManager.default.createDirectory(at: themes, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: root) }
    try """
    background = #010203
    clipboard-read = allow
    clipboard-write = allow
    command = /bin/false
    font-size = 40
    """.write(to: themes.appendingPathComponent("Loud"), atomically: true, encoding: .utf8)
    let user = root.appendingPathComponent("config")
    try "clipboard-read = deny\nclipboard-write = ask\n".write(to: user, atomically: true, encoding: .utf8)
    let app = root.appendingPathComponent("swiftterminal-config")
    try "desktop-notifications = true\ntheme = Loud\n".write(to: app, atomically: true, encoding: .utf8)

    let settings = GhosttyApp.shared
    defer { settings.load(files: []) }
    settings.load(files: [user.path, app.path], themeDirectories: [themes])
    #expect(settings.clipboard == ClipboardSettings(read: .deny, write: .ask))
    #expect(settings.colors["background"] == "#010203")
    #expect(settings.command == nil)
    #expect(settings.fontSize == 13)

    // Named in the user's own config, before its keys, the theme still cannot override them.
    try "theme = Loud\nclipboard-read = deny\n".write(to: user, atomically: true, encoding: .utf8)
    settings.load(files: [user.path], themeDirectories: [themes])
    #expect(settings.clipboard == ClipboardSettings(read: .deny, write: .allow))
  }
}

/// A session that does nothing, so that a view in a test window spawns no shell.
final class IdleSession: TerminalSessionProtocol {
  func start(receive _: @escaping @Sendable (SessionEvent) -> Void, clipboard _: SessionClipboard) throws {}
  func send(_: Data) {}
  func key(_: TerminalKeyInput) {}
  func configureColors(_: [String: String]) {}
  func configureClipboard(_: ClipboardSettings) {}
  func paste(_: String) {}
  func resize(columns _: Int, rows _: Int, cellWidth _: Int, cellHeight _: Int) {}
  func scroll(delta _: Int) {}
  func scroll(toRow _: Int) {}
  func select(_: TerminalSelectionInput) {}
  func selectAll() {}
  func copySelection() {}
  func search(_: String?) {}
  func navigateSearch(forward _: Bool) {}
  func mouse(x _: Double, y _: Double, button _: UInt32, action _: UInt32, modifiers _: UInt16) {}
  func focus(_: Bool) {}
  func close() {}
}

@Suite("OSC 52 prompts in the view")
@MainActor struct ClipboardPromptViewTests {
  /// A view in a window, whose prompts are recorded instead of shown as sheets.
  @MainActor private final class Pane {
    let window: NSWindow
    let container: NSView
    let view: TerminalView
    var prompts: [NSAlert] = []
    /// Stands in for the window's key status: a test process cannot make a window key.
    var windowKey = true

    init() {
      window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 400, height: 300), styleMask: [.titled],
                        backing: .buffered, defer: true)
      container = NSView(frame: NSRect(x: 0, y: 0, width: 400, height: 300))
      view = TerminalView(frame: NSRect(x: 0, y: 0, width: 400, height: 300))
      window.isReleasedWhenClosed = false
      window.title = "Selected tab"
      view.session = IdleSession()
      view.presentClipboardPrompt = { [unowned self] alert, _, _ in prompts.append(alert) }
      view.windowHasKeyFocus = { [unowned self] _ in windowKey }
      window.contentView = container
      container.addSubview(view)
      window.makeFirstResponder(view)
    }

    func close() {
      view.teardown()
      window.close()
    }
  }

  private func responder(_ reply: Shared<ClipboardReply?>) -> ClipboardResponder {
    ClipboardResponder(completion: { reply.set($0) })
  }

  @Test func leavingTheWindowDeniesTheOpenQuestion() {
    let pane = Pane()
    defer { pane.close() }
    let reply = Shared<ClipboardReply?>(nil)
    let responder = responder(reply)
    pane.view.answerClipboard(.read(confirm: true), responder)
    #expect(pane.prompts.count == 1)
    #expect(!responder.isFinished)
    pane.view.removeFromSuperview()
    #expect(responder.isFinished)
    #expect(reply.value == .denied)
    #expect(pane.view.clipboardPrompts.isEmpty)
  }

  @Test func movingToAnotherWindowDeniesTheOpenQuestion() {
    let pane = Pane()
    defer { pane.close() }
    let reply = Shared<ClipboardReply?>(nil)
    let responder = responder(reply)
    pane.view.answerClipboard(.write("text"), responder)
    let other = Pane()
    defer { other.close() }
    other.container.addSubview(pane.view)
    #expect(reply.value == .denied)
  }

  @Test func aReadWithoutAWindowIsDeniedEvenWhenAllowed() {
    let view = TerminalView(frame: NSRect(x: 0, y: 0, width: 100, height: 100))
    defer { view.teardown() }
    let reply = Shared<ClipboardReply?>(nil)
    view.answerClipboard(.read(confirm: false), responder(reply))
    #expect(reply.value == .denied)
  }

  @Test func anOccludedPaneIsNotAskedAbout() {
    let pane = Pane()
    defer { pane.close() }
    pane.view.setOccluded(true)
    let reply = Shared<ClipboardReply?>(nil)
    pane.view.answerClipboard(.read(confirm: true), responder(reply))
    #expect(reply.value == .denied)
    #expect(pane.prompts.isEmpty)
  }

  @Test func aPaneInAHiddenTabIsNotAskedAbout() {
    let pane = Pane()
    defer { pane.close() }
    pane.container.isHidden = true
    let reply = Shared<ClipboardReply?>(nil)
    pane.view.answerClipboard(.write("text"), responder(reply))
    #expect(reply.value == .denied)
    #expect(pane.prompts.isEmpty)
  }

  /// Opens a question on a visible pane, runs `hide`, and returns the reply and whether the
  /// question is still recorded.
  private func questionAfter(_ hide: (Pane) -> Void) -> (ClipboardReply?, Bool) {
    let pane = Pane()
    defer { pane.close() }
    let reply = Shared<ClipboardReply?>(nil)
    pane.view.answerClipboard(.read(confirm: true), responder(reply))
    #expect(pane.prompts.count == 1)
    #expect(reply.value == nil)
    hide(pane)
    return (reply.value, pane.view.clipboardPrompts.isEmpty)
  }

  @Test func occludingThePaneDeniesTheOpenQuestion() {
    let (reply, cleared) = questionAfter { $0.view.setOccluded(true) }
    #expect(reply == .denied)
    #expect(cleared)
  }

  @Test func hidingAViewAboveThePaneDeniesTheOpenQuestion() {
    // A tab switch or a zoomed split hides a view above the pane.
    let (reply, cleared) = questionAfter { $0.container.isHidden = true }
    #expect(reply == .denied)
    #expect(cleared)
  }

  @Test func hidingThePaneItselfDeniesTheOpenQuestion() {
    let (reply, _) = questionAfter { $0.view.isHidden = true }
    #expect(reply == .denied)
  }

  @Test func showingThePaneAgainKeepsTheQuestion() {
    let (reply, cleared) = questionAfter { $0.view.setOccluded(false) }
    #expect(reply == nil)
    #expect(!cleared)
  }

  @Test func theQuestionNamesThePaneItself() throws {
    let pane = Pane()
    defer { pane.close() }
    pane.view.paneTitle = "vim notes.txt"
    let reply = Shared<ClipboardReply?>(nil)
    pane.view.answerClipboard(.read(confirm: true), responder(reply))
    let alert = try #require(pane.prompts.first)
    #expect(alert.informativeText.contains("\"vim notes.txt\""))
    #expect(!alert.informativeText.contains("Selected tab"))
    #expect(reply.value == nil)
  }
}
