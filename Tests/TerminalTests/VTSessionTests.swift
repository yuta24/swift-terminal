import Foundation
import GhosttyVt
@testable import TerminalSession
import Testing

@Suite("libghostty-vt integration")
struct VTScreenTests {
  @Test func streamingUnicodeStylesAndCursor() throws {
    let screen = try VTScreen(columns: 20, rows: 3)
    let bytes = Array("\u{1b}[1;3;4;38;2;12;34;56m日e\u{301}\u{1b}[0m!".utf8)
    // Exercise UTF-8 and escape sequences split at every byte boundary.
    for byte in bytes {
      screen.feed(Data([byte]))
    }
    let frame = screen.frame()
    #expect(frame.rows[0][0].text == "日")
    #expect(frame.rows[0][0].width == 2)
    #expect(frame.rows[0][1].width == 0)
    #expect(frame.rows[0][0].foreground == TerminalColor(12, 34, 56))
    #expect(frame.rows[0][0].flags & 0x103 == 0x103)
    #expect(frame.rows[0][2].text == "e\u{301}")
    #expect(frame.cursorColumn == 4)
  }

  @Test func screenScrollbackResizeAndAlternateScreen() throws {
    let screen = try VTScreen(columns: 20, rows: 3)
    screen.feed(Data((0 ..< 15).map { "line\($0)\r\n" }.joined().utf8))
    let bottom = screen.frame()
    #expect(bottom.scrollTotal > bottom.scrollLength)
    screen.scroll(tag: GHOSTTY_TERMINAL_SCROLL_VIEWPORT_TOP, value: 0)
    #expect(screen.frame().rows[0].map(\.text).joined().hasPrefix("line0"))
    screen.feed(Data("\u{1b}[?1049h\u{1b}[HALT".utf8))
    #expect(screen.frame().rows[0].map(\.text).joined().hasPrefix("ALT"))
    screen.feed(Data("\u{1b}[?1049l".utf8))
    screen.resize(columns: 30, rows: 5, cellWidth: 9, cellHeight: 18)
    #expect(screen.frame().columns == 30)
    #expect(screen.frame().rows.count == 5)
  }

  @Test func effectsAndQueryReplies() throws {
    let screen = try VTScreen()
    var title = "", cwd = "", bells = 0, finished: Int16?
    var replies = Data()
    screen.receive = { event in
      switch event {
      case let .title(value): title = value
      case let .workingDirectory(value): cwd = value
      case .bell: bells += 1
      case let .commandFinished(code, _): finished = code
      default: break
      }
    }
    screen.write = { replies.append($0) }
    let sequences = "\u{7}\u{1b}]2;Session title\u{7}"
      + "\u{1b}]7;file://localhost/tmp\u{7}\u{1b}]133;C\u{7}\u{1b}]133;D;7\u{7}\u{1b}[6n"
    screen.feed(Data(sequences.utf8))
    #expect(title == "Session title")
    #expect(cwd == "/tmp")
    #expect(bells == 1)
    #expect(finished == 7)
    let reply = String(data: replies, encoding: .utf8) ?? ""
    #expect(reply.contains("[1;1R"))
  }

  @Test func keyPasteMouseAndFocusEncoders() throws {
    let screen = try VTScreen()
    var output = Data()
    screen.write = { output.append($0) }
    screen.key(TerminalKeyInput(
      code: GHOSTTY_KEY_C.rawValue,
      modifiers: UInt16(GHOSTTY_MODS_CTRL),
      consumedModifiers: 0,
      text: "c",
      unshifted: 99,
      action: GHOSTTY_KEY_ACTION_PRESS.rawValue,
      composing: false
    ))
    #expect(output == Data([3]))
    output.removeAll()
    screen.feed(Data("\u{1b}[?1h".utf8))
    screen.key(TerminalKeyInput(code: GHOSTTY_KEY_ARROW_UP.rawValue, modifiers: 0, consumedModifiers: 0,
                                text: "", unshifted: 0, action: GHOSTTY_KEY_ACTION_PRESS.rawValue, composing: false))
    #expect(output == Data("\u{1b}OA".utf8))
    output.removeAll()
    screen.feed(Data("\u{1b}[?2004h".utf8))
    screen.paste("a\nb")
    #expect(String(data: output, encoding: .utf8) == "\u{1b}[200~a\nb\u{1b}[201~")
    output.removeAll()
    screen.focus(true)
    #expect(output.isEmpty)
    screen.feed(Data("\u{1b}[?1004h\u{1b}[?1000h\u{1b}[?1006h".utf8))
    screen.focus(true)
    #expect(output == Data("\u{1b}[I".utf8))
    output.removeAll()
    screen.mouse(x: 0, y: 0, button: GHOSTTY_MOUSE_BUTTON_LEFT.rawValue,
                 action: GHOSTTY_MOUSE_ACTION_PRESS.rawValue, modifiers: 0)
    #expect(String(data: output, encoding: .utf8) == "\u{1b}[<0;1;1M")
  }

  @Test func commandDurationUsesNanoseconds() throws {
    let screen = try VTScreen()
    var duration: UInt64 = 0
    screen.receive = { event in
      if case let .commandFinished(_, elapsed) = event { duration = elapsed }
    }
    screen.feed(Data("\u{1b}]133;C\u{7}".utf8))
    screen.commandStart = DispatchTime.now().uptimeNanoseconds - 2_000_000_000
    screen.feed(Data("\u{1b}]133;D;0\u{7}".utf8))
    #expect(duration >= 2_000_000_000)
    #expect(duration < 3_000_000_000)
  }

  @Test func cwdSchemesAndPercentEncoding() {
    #expect(VTScreen.workingDirectoryPath("file://localhost/tmp/a%20b") == "/tmp/a b")
    #expect(VTScreen.workingDirectoryPath("kitty-shell-cwd://localhost/tmp/a%2520b") == "/tmp/a%20b")
    #expect(VTScreen.workingDirectoryPath("file://remote.invalid/tmp") == nil)
    #expect(VTScreen.workingDirectoryPath("https://localhost/tmp") == nil)
  }

  @Test func selectionSearchAndColors() throws {
    let screen = try VTScreen(columns: 30, rows: 3)
    var copied = "", count = 0
    screen.receive = { event in
      if case let .clipboard(value) = event { copied = value }
      if case let .searchResults(total, _) = event { count = total }
    }
    screen.configureColors(["background": "#123456", "palette:1": "#abcdef"])
    screen.feed(Data("hello world hello".utf8))
    screen.select(x: 0, y: 0, phase: 0, clicks: 1, rectangle: false)
    screen.select(x: 4, y: 0, phase: 1, clicks: 1, rectangle: false)
    screen.copySelection()
    #expect(copied == "hello")
    screen.key(TerminalKeyInput(code: GHOSTTY_KEY_META_LEFT.rawValue, modifiers: UInt16(GHOSTTY_MODS_SUPER),
                                consumedModifiers: 0, text: "", unshifted: 0,
                                action: GHOSTTY_KEY_ACTION_PRESS.rawValue, composing: false))
    #expect(screen.frame().rows[0][0].selected)
    screen.search("hello")
    #expect(count == 2)
    screen.navigateSearch(forward: true)
    #expect(screen.frame().background == TerminalColor(0x12, 0x34, 0x56))
    screen.search(nil)
    #expect(count == 0)
  }

  @Test func defaultScrollbackRetainsHistory() throws {
    let screen = try VTScreen(columns: 80, rows: 24)
    var configured = 0
    #expect(
      ghostty_terminal_get(screen.terminal, GHOSTTY_TERMINAL_DATA_SCROLLBACK_MAX_BYTES, &configured)
        == GHOSTTY_SUCCESS
    )
    #expect(configured == SessionConfiguration.defaultScrollbackMaxBytes)
    screen.feed(Data((0 ..< 2000).map { "line\($0)\r\n" }.joined().utf8))
    #expect(screen.frame().scrollTotal >= 2000)
  }

  @Test func selectionDragAutoscrollsIntoScrollback() throws {
    let screen = try VTScreen(columns: 20, rows: 8)
    var copied = ""
    screen.receive = { event in
      if case let .clipboard(value) = event { copied = value }
    }
    screen.feed(Data((0 ..< 40).map { "line\(String(format: "%02d", $0))\r\n" }.joined().utf8))
    let bottom = screen.frame()
    #expect(bottom.scrollOffset > 0)
    screen.select(TerminalSelectionInput(x: 0, y: 0, phase: 0, clicks: 1, rectangle: false, pixelX: 1, pixelY: 1))
    screen.select(TerminalSelectionInput(
      x: 0, y: -1, phase: 1, clicks: 1, rectangle: false,
      pixelX: 1, pixelY: -Double(screen.cellHeight)
    ))
    #expect(screen.selectionAutoscroll == GHOSTTY_SELECTION_GESTURE_AUTOSCROLL_UP)
    var ticks = 0
    for _ in 0 ..< 16 where screen.tickSelectionAutoscroll() {
      ticks += 1
    }
    #expect(ticks > 0)
    let scrolled = screen.frame()
    #expect(scrolled.scrollOffset < bottom.scrollOffset)
    screen.copySelection()
    #expect(!copied.isEmpty)
  }
}

@Suite("Search selection")
struct VTScreenSearchSelectionTests {
  @Test(arguments: [nil, ""] as [String?])
  func clearingSearchClearsMatchSelection(query: String?) throws {
    let screen = try VTScreen(columns: 20, rows: 3)
    screen.feed(Data("hello world".utf8))
    screen.search("world")
    try #require(screen.frame().rows[0][6].selected)

    screen.search(query)

    #expect(!screen.frame().rows.joined().contains { $0.selected })
  }

  @Test func clearingSearchPreservesSelectionMadeBeforeSearch() throws {
    let screen = try VTScreen(columns: 20, rows: 3)
    screen.feed(Data("hello world".utf8))
    screen.select(x: 0, y: 0, phase: 0, clicks: 1, rectangle: false)
    screen.select(x: 4, y: 0, phase: 1, clicks: 1, rectangle: false)
    screen.select(x: 4, y: 0, phase: 2, clicks: 1, rectangle: false)
    let selection = screen.frame().rows.map { $0.map(\.selected) }
    try #require(selection[0][0])

    screen.search("missing")
    screen.search(nil)

    #expect(screen.frame().rows.map { $0.map(\.selected) } == selection)

    screen.search("hello")
    #expect(screen.frame().rows.map { $0.map(\.selected) } == selection)
    screen.search(nil)
    #expect(!screen.frame().rows.joined().contains { $0.selected })
  }

  @Test func clearingSearchPreservesSelectionMadeAfterMatch() throws {
    let screen = try VTScreen(columns: 20, rows: 3)
    screen.feed(Data("hello world".utf8))
    screen.search("hello")
    let selection = screen.frame().rows.map { $0.map(\.selected) }
    try #require(selection[0][0])

    screen.select(x: 0, y: 0, phase: 0, clicks: 1, rectangle: false)
    screen.select(x: 4, y: 0, phase: 1, clicks: 1, rectangle: false)
    screen.select(x: 4, y: 0, phase: 2, clicks: 1, rectangle: false)
    screen.search(nil)

    #expect(screen.frame().rows.map { $0.map(\.selected) } == selection)

    screen.search("world")
    try #require(screen.frame().rows[0][6].selected)
    screen.search(nil)
    #expect(!screen.frame().rows.joined().contains { $0.selected })
  }
}

private final class SessionEvents: @unchecked Sendable {
  private let condition = NSCondition()
  private var events: [SessionEvent] = []
  func append(_ event: SessionEvent) {
    condition.lock()
    events.append(event)
    condition.broadcast()
    condition.unlock()
  }

  var lastFrameText: String {
    condition.lock()
    defer { condition.unlock() }
    for event in events.reversed() {
      if case let .frame(frame) = event { return frame.rows.map { $0.map(\.text).joined() }.joined(separator: "\n") }
    }
    return "no frames"
  }

  func wait(timeout: TimeInterval = 5, until predicate: ([SessionEvent]) -> Bool) -> Bool {
    condition.lock()
    defer { condition.unlock() }
    let deadline = Date().addingTimeInterval(timeout)
    while !predicate(events) {
      if !condition.wait(until: deadline) { return predicate(events) }
    }
    return true
  }
}

@Suite("PTY session")
struct PTYSessionTests {
  @Test func spawnCwdResizeInputAndExit() throws {
    let events = SessionEvents()
    let command = "printf '\\033]7;file://localhost/tmp\\007'; printf READY; read line; "
      + "stty size; ls -d .; pwd; printf 'INPUT:%s' \"$line\"; exit 7"
    let config = SessionConfiguration(shell: "/bin/sh", arguments: ["sh", "-c", command],
                                      workingDirectory: "/tmp", environment: ["PATH": "/usr/bin:/bin"])
    let session = PTYSession(configuration: config)
    defer { session.close() }
    try session.start { events.append($0) }
    #expect(events.wait { events in
      events.contains { if case .workingDirectory("/tmp") = $0 { true } else { false } }
    })
    session.resize(columns: 93, rows: 31, cellWidth: 8, cellHeight: 16)
    session.send(Data("hello\n".utf8))
    #expect(events.wait { events in events.contains { if case .exited(7, _) = $0 { true } else { false } } })
    #expect(events.wait { events in
      events.contains {
        guard case let .frame(frame) = $0 else { return false }
        let text = frame.rows.map { $0.map(\.text).joined() }.joined(separator: "\n")
        return text.contains("31 93") && text.contains("INPUT:hello") && text.contains("/tmp")
      }
    })
  }

  @Test func vimAlternateScreenAndResize() throws {
    let events = SessionEvents()
    let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
      .deletingLastPathComponent().deletingLastPathComponent()
    let resources = root.appendingPathComponent("Sources/Terminal/Resources/ghostty-resources").path
    let config = SessionConfiguration(shell: "/usr/bin/vim",
                                      arguments: ["vim", "-Nu", "NONE", "-n", "-i", "NONE", "--noplugin"],
                                      workingDirectory: root.path,
                                      environment: ["PATH": "/usr/bin:/bin", "HOME": root.path],
                                      resourcesDirectory: resources)
    let session = PTYSession(configuration: config)
    defer { session.close() }
    try session.start { events.append($0) }
    let ready = events.wait { events in
      events.contains {
        guard case let .frame(frame) = $0 else { return false }
        return frame.rows.contains { $0.map(\.text).joined().contains("VIM - Vi IMproved") }
      }
    }
    #expect(ready, "\(events.lastFrameText)")
    session.resize(columns: 96, rows: 30, cellWidth: 9, cellHeight: 18)
    session.send(Data("iVT_SMOKE\u{1b}".utf8))
    #expect(events.wait { events in
      events.contains {
        guard case let .frame(frame) = $0, frame.columns == 96, frame.rows.count == 30 else { return false }
        return frame.rows.contains { $0.map(\.text).joined().contains("VT_SMOKE") }
      }
    })
    session.send(Data(":q!\r".utf8))
    #expect(events.wait { events in events.contains { if case .exited(0, _) = $0 { true } else { false } } })
  }

  @Test func closeIsIdempotentAndReapsIgnoringChild() throws {
    let events = SessionEvents()
    let session = PTYSession(configuration: SessionConfiguration(shell: "/bin/sh",
                                                                 arguments: ["sh", "-c", "printf READY; exec sleep 30"],
                                                                 environment: ["PATH": "/usr/bin:/bin"]))
    try session.start { events.append($0) }
    #expect(events.wait { events in
      events.contains {
        if case let .frame(frame) = $0 { return frame.rows.first?.map(\.text).joined().contains("READY") == true }
        return false
      }
    })
    session.close()
    session.close()
    #expect(events.wait { events in events.contains { if case .exited = $0 { true } else { false } } })
    // Starting a closed/already-started session must not create another child.
    #expect(throws: (any Error).self) { try session.start { _ in } }
  }
}
