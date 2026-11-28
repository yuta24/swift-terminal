import AppKit
import Foundation
@testable import Terminal
@testable import TerminalSession
import Testing

// OSC 52 questions go only to the focused pane (its window key, the view first responder, and
// not unfocused by the app), and end when the focus moves away; showing the question's own
// sheet is not a loss of focus.

/// Another view that can take the first responder, as a second split would.
private final class OtherPane: NSView {
  override var acceptsFirstResponder: Bool {
    true
  }
}

@Suite("OSC 52 prompts and focus")
@MainActor struct ClipboardPromptFocusTests {
  @MainActor private final class Focused {
    let window: NSWindow
    let view: TerminalView
    let other = OtherPane(frame: NSRect(x: 200, y: 0, width: 200, height: 300))
    var prompts: [NSAlert] = []
    var windowKey = true

    init(realSheet: Bool = false) {
      // Off screen: a real sheet needs its window ordered in.
      window = NSWindow(contentRect: NSRect(x: -20000, y: -20000, width: 400, height: 300), styleMask: [.titled],
                        backing: .buffered, defer: false)
      view = TerminalView(frame: NSRect(x: 0, y: 0, width: 200, height: 300))
      window.isReleasedWhenClosed = false
      view.session = IdleSession()
      if !realSheet {
        view.presentClipboardPrompt = { [unowned self] alert, _, _ in prompts.append(alert) }
      }
      view.windowHasKeyFocus = { [unowned self] _ in windowKey }
      let container = NSView(frame: NSRect(x: 0, y: 0, width: 400, height: 300))
      window.contentView = container
      container.addSubview(view)
      container.addSubview(other)
      if realSheet { window.orderFront(nil) }
      window.makeFirstResponder(view)
    }

    func ask(_ request: ClipboardRequest = .read(confirm: true)) -> Shared<ClipboardReply?> {
      let reply = Shared<ClipboardReply?>(nil)
      view.answerClipboard(request, ClipboardResponder(completion: { reply.set($0) }))
      return reply
    }

    /// Lets main run the blocks the view queued (a nested run loop would not drain the main
    /// queue, which runs this test).
    func settle() async {
      try? await Task.sleep(for: .milliseconds(50))
    }

    func close() {
      view.teardown()
      window.close()
    }
  }

  // MARK: Only the focused pane is asked

  @Test func theFocusedPaneIsAsked() {
    let pane = Focused()
    defer { pane.close() }
    let reply = pane.ask()
    #expect(pane.prompts.count == 1)
    #expect(reply.value == nil)
  }

  @Test func aPaneThatIsNotFirstResponderIsDenied() {
    let pane = Focused()
    defer { pane.close() }
    pane.window.makeFirstResponder(pane.other)
    let read = pane.ask()
    let write = pane.ask(.write("text"))
    #expect(read.value == .denied)
    #expect(write.value == .denied)
    #expect(pane.prompts.isEmpty)
  }

  @Test func aPaneInAWindowThatIsNotKeyIsDenied() {
    let pane = Focused()
    defer { pane.close() }
    pane.windowKey = false
    #expect(pane.ask().value == .denied)
    #expect(pane.prompts.isEmpty)
  }

  @Test func aPaneTheAppUnfocusedIsDenied() {
    let pane = Focused()
    defer { pane.close() }
    pane.view.setFocus(false)
    pane.window.makeFirstResponder(pane.view)
    #expect(pane.ask(.write("text")).value == .denied)
    #expect(pane.prompts.isEmpty)
  }

  @Test func anAllowedReadIgnoresFocus() {
    let pane = Focused()
    defer { pane.close() }
    pane.window.makeFirstResponder(pane.other)
    pane.windowKey = false
    #expect(pane.ask(.read(confirm: false)).value != .denied)
  }

  // MARK: Focus moving away ends the question

  @Test func movingTheFirstResponderDeniesTheOpenQuestion() {
    let pane = Focused()
    defer { pane.close() }
    let reply = pane.ask()
    pane.window.makeFirstResponder(pane.other)
    #expect(reply.value == .denied)
    #expect(pane.view.clipboardPrompts.isEmpty)
  }

  @Test func unfocusingThePaneDeniesTheOpenQuestion() {
    let pane = Focused()
    defer { pane.close() }
    let reply = pane.ask(.write("text"))
    pane.view.setFocus(false)
    #expect(reply.value == .denied)
  }

  @Test func theWindowResigningKeyDeniesTheOpenQuestion() async {
    let pane = Focused()
    defer { pane.close() }
    let reply = pane.ask()
    pane.windowKey = false
    NotificationCenter.default.post(name: NSWindow.didResignKeyNotification, object: pane.window)
    await pane.settle()
    #expect(reply.value == .denied)
  }

  // MARK: Showing the sheet is not a loss of focus

  /// The key status moves to the question's own sheet: the window resigns key, but the pane
  /// still has the focus (`windowIsKeyOrShowingSheet` counts the sheet).
  @Test func keyMovingToTheSheetKeepsTheQuestion() async {
    let pane = Focused()
    defer { pane.close() }
    let reply = pane.ask()
    NotificationCenter.default.post(name: NSWindow.didResignKeyNotification, object: pane.window)
    await pane.settle()
    #expect(reply.value == nil)
  }

  @Test func anotherWindowResigningKeyKeepsTheQuestion() async {
    let pane = Focused()
    defer { pane.close() }
    let reply = pane.ask()
    let elsewhere = NSWindow(contentRect: .zero, styleMask: [], backing: .buffered, defer: true)
    elsewhere.isReleasedWhenClosed = false
    pane.windowKey = false
    NotificationCenter.default.post(name: NSWindow.didResignKeyNotification, object: elsewhere)
    await pane.settle()
    #expect(reply.value == nil)
  }

  /// A real sheet: showing it leaves the pane its window's first responder and calls no
  /// `resignFirstResponder`, so the question stays.
  @Test func showingARealSheetKeepsTheQuestion() async {
    let pane = Focused(realSheet: true)
    defer { pane.close() }
    let reply = pane.ask()
    await pane.settle()
    #expect(pane.window.attachedSheet != nil)
    #expect(pane.window.firstResponder === pane.view)
    #expect(reply.value == nil)
    // Denying takes the sheet down.
    pane.view.setFocus(false)
    await pane.settle()
    #expect(reply.value == .denied)
    #expect(pane.window.attachedSheet == nil)
  }
}
