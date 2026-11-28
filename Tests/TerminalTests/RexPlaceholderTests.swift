import Foundation
@testable import TerminalSession
import Testing

/// Panes for blocks that are not terminals.
@Suite("Rex non-terminal placeholder")
struct RexPlaceholderTests {
  static func view() throws -> RexSessionView {
    try RexSessionView(json: JSONValue.parse(Data(#"""
    {"revision":3,"session_id":"session:s","active_window_id":"window:w","windows":[{"window_id":"window:w",
     "focused_block_id":"block:t","layers":[{"kind":"tiled","blocks":[
      {"block_id":"block:t","creator_name":"com.superlogical.terminal","flavor":"com.superlogical.terminal.shell"},
      {"block_id":"block:b","creator_name":"com.example.browser","flavor":"com.example.browser.page"}]}]}]}
    """#.utf8)))
  }

  @Test func findsNonTerminalBlocks() throws {
    let view = try Self.view()
    #expect(view.nonTerminalBlock(id: "block:b")?.flavor == "com.example.browser.page")
    #expect(view.nonTerminalBlock(id: "block:t") == nil)
    #expect(view.nonTerminalBlock(id: "block:missing") == nil)
    #expect(view.nonTerminalBlock(id: nil) == nil)
    #expect(view.preferredTerminalBlock(id: "block:b", exact: true) == nil)
  }

  @Test func placeholderIsCenteredWithoutACursor() throws {
    let screen = try #require(RexRemoteSession.placeholderScreen(
      columns: 60,
      rows: 11,
      detail: "com.example.browser.page"
    ))
    let frame = screen.frame()
    let lines = frame.plainText.split(separator: "\n", omittingEmptySubsequences: false).map(String.init)
    let message = try #require(lines.firstIndex { $0.contains(RexRemoteSession.placeholderMessage) })
    #expect(message == 4)
    #expect(lines[message + 1].trimmingCharacters(in: .whitespaces) == "com.example.browser.page")
    // 13 wide characters: 26 cells, centered in 60.
    #expect(lines[message].prefix { $0 == " " }.count == 17)
    #expect(!frame.cursorVisible)
  }

  @Test func displayWidthCountsWideCharacters() {
    #expect(RexRemoteSession.displayWidth(RexRemoteSession.placeholderMessage) == 26)
    #expect(RexRemoteSession.displayWidth("abc") == 3)
  }
}
