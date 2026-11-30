import Foundation
@testable import Mods
import Testing

@Suite(.timeLimit(.minutes(1)))
struct ModElementsTests {
  @Test func decodesElementsAndClipsUTF8AtTheirOwnLimits() async throws {
    let runtime = ModRuntime(modID: "elements", state: testState(), timeLimit: .seconds(5))
    await runtime.start(source: """
    st.render(() => st.scroll({ maxHeight: 280 },
      st.input({ value: "a".repeat(4094) + "日本語", placeholder: "Filter", autofocus: true }),
      st.code("𠮷".repeat(300000), { language: "diff" }),
      st.text("Notice", { color: "yellow", lineLimit: 2 }),
      st.button("Open", () => {}, { style: "plain" })
    ));
    """)
    await runtime.close()
    let node = try #require(await collect(runtime.nodes).first)
    guard case let .scroll(maxHeight, children) = node, children.count == 4,
          case let .input(input) = children[0], case let .code(code, language) = children[1],
          case let .button(label, _, style) = children[3] else {
      Issue.record("Expected a scroll containing input, code, text, and button.")
      return
    }
    #expect(maxHeight == 280)
    #expect(input.value == String(repeating: "a", count: 4094))
    #expect(input.placeholder == "Filter")
    #expect(input.autofocus)
    #expect(code.utf8.count <= ModLimits.codeBytes)
    #expect(code.utf8.count > ModLimits.codeBytes - 4)
    #expect(code.hasSuffix("\n(truncated)"))
    #expect(!code.contains("\u{FFFD}"))
    #expect(language == .diff)
    #expect(children[2] == .text("Notice", style: .body, color: .yellow, lineLimit: 2))
    #expect(label == "Open")
    #expect(style == .plain)
  }

  @Test func scrollChildrenCountTowardTheLimitButCodeLinesDoNot() async {
    let runtime = ModRuntime(modID: "tree", state: testState(), timeLimit: .seconds(5))
    await runtime.start(source: """
    st.render(state => state.tabs[0].title === "First"
      ? st.code("line\\n".repeat(2049))
      : st.scroll({}, ...Array.from({ length: 2048 }, () => st.text("row"))));
    """)
    await runtime.updateState(testState(title: "Too many"))
    await runtime.close()
    #expect(await collect(runtime.nodes) == [.code(String(repeating: "line\n", count: 2049), language: .plain)])
    #expect(await collect(runtime.effects) == [.error("The panel tree is too large.")])
  }

  @Test func inputEventsUseCurrentHandlersAndAcknowledgeTheLatestEdit() async throws {
    let runtime = ModRuntime(modID: "input", state: testState(), timeLimit: .seconds(5))
    await runtime.start(source: """
    let value = "";
    st.render(() => st.input({
      value,
      onChange: next => { value = next.toUpperCase(); },
      onSubmit: text => st.toast(text)
    }));
    """)
    await runtime.input(.change, path: [], text: "first", revision: 1)
    await runtime.input(.change, path: [], text: "second", revision: 2)
    await runtime.input(.submit, path: [], text: "second", revision: 3)
    await runtime.close()
    #expect(await collect(runtime.effects) == [.toast("second")])
    let node = try #require(await collect(runtime.nodes).first)
    #expect(node == .input(ModNode.Input(path: [], value: "SECOND", placeholder: "", autofocus: false, revision: 3)))
  }

  @Test func codeSharesABudgetAcrossEachRenderTree() async throws {
    let runtime = ModRuntime(modID: "code-budget", state: testState(), timeLimit: .seconds(5))
    await runtime.start(source: """
    const shared = "x".repeat(1048576);
    const tree = () => st.box({},
      st.code("x".repeat(1048560)),
      ...Array.from({ length: 20 }, () => st.code(shared))
    );
    st.render(tree);
    st.overlay.open(tree, { width: 200, height: 200 });
    """)
    let latest = await runtime.presentations.first { _ in true }
    await runtime.close()
    let presentation = try #require(latest)
    for node in [presentation.node, presentation.overlay?.node] {
      guard case let .box(_, _, _, _, children) = node else {
        Issue.record("Expected the code blocks in both render trees.")
        continue
      }
      let blocks = children.compactMap { if case let .code(text, _) = $0 { text } else { nil } }
      try #require(blocks.count == 21)
      #expect(blocks.reduce(0) { $0 + $1.utf8.count } == ModLimits.codeRenderBytes)
      #expect(blocks[4].utf8.count == 16)
      #expect(blocks[4].hasSuffix("(truncated)"))
      let hasMoreText = blocks.dropFirst(5).contains { !$0.isEmpty }
      #expect(!hasMoreText)
    }
  }

  @Test(arguments: [
    ("profile.terminal", false), ("session.term", false), ("executable", true),
    ("installer.pkg", false), ("disk.dmg", false), ("profile.mobileconfig", false),
    ("test.shortcut", false), ("program.tcl", false), ("index.html", false),
    ("favorite.webloc", false), ("source.py", false), ("source.js", false),
    ("README", false), ("note.unknown-st-terminal-type", false), ("photo.png", false), ("manual.pdf", false)
  ])
  func openChoosesADispositionForFiles(_ name: String, executable: Bool) async throws {
    let fixture = try ModExecFixture()
    defer { fixture.remove() }
    let file = fixture.root.appendingPathComponent(name)
    let contents: Data = switch name {
    case "photo.png":
      try #require(
        Data(
          base64Encoded: "iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAQAAAC1HAwCAAAAC0lEQVR42mP8/x8AAwMCAO+aokYAAAAASUVORK5CYII="
        )
      )
    case "manual.pdf":
      Data("%PDF-1.4\n%%EOF\n".utf8)
    default:
      Data("sample text 日本語\n".utf8)
    }
    try contents.write(to: file)
    let mode = executable ? 0o700 : 0o600
    try FileManager.default.setAttributes([.posixPermissions: mode], ofItemAtPath: file.path)
    let expected: ModOpenTarget = switch name {
    case "source.py", "source.js", "README", "note.unknown-st-terminal-type": .text(file)
    case "photo.png", "manual.pdf": .document(file)
    default: .reveal(file)
    }
    let runtime = ModRuntime(modID: "safe-open", state: testState(), timeLimit: .seconds(5))
    let link = fixture.root.appendingPathComponent("link.txt")
    try FileManager.default.createSymbolicLink(at: link, withDestinationURL: file)
    try await runtime.start(source: """
    st.open(\(jsString(file.path)));
    st.open(\(jsString(file.absoluteString)));
    st.open(\(jsString(link.path)));
    """)
    await runtime.close()
    #expect(await collect(runtime.effects) == Array(repeating: .open(expected), count: 3))
  }

  @Test func unknownFilesUseABoundedUnicodeTextCheck() throws {
    let fixture = try ModExecFixture()
    defer { fixture.remove() }
    let utf16 = fixture.root.appendingPathComponent("note")
    let binary = fixture.root.appendingPathComponent("data")
    let long = fixture.root.appendingPathComponent("long.unknown-st-terminal-type")
    let text = try #require("日本語\n".data(using: .utf16))
    try text.write(to: utf16)
    try Data([0, 1, 2, 0xFF]).write(to: binary)
    try (String(repeating: "x", count: 8191) + "日本語").write(to: long, atomically: true, encoding: .utf8)
    #expect(try ModOpenTarget.resolve(utf16.path) == .text(utf16))
    #expect(try ModOpenTarget.resolve(binary.path) == .reveal(binary))
    #expect(try ModOpenTarget.resolve(long.path) == .text(long))
  }

  @Test func openValidatesTargetsBeforeSendingAnEffect() async throws {
    let fixture = try ModExecFixture()
    defer { fixture.remove() }
    let file = fixture.root.appendingPathComponent("a # file.txt")
    try Data().write(to: file)
    let runtime = ModRuntime(modID: "open", state: testState(), timeLimit: .seconds(5))
    try await runtime.start(source: """
    st.open("https://example.com/issues/1");
    st.open(\(jsString(file.path)));
    st.open(\(jsString(file.absoluteString)));
    for (const path of ["relative", "https:relative", "ssh://example.com", "/nonexistent/mod-file"]) {
      try { st.open(path); } catch (e) { st.toast("invalid"); }
    }
    """)
    await runtime.close()
    let url = try #require(URL(string: "https://example.com/issues/1"))
    #expect(await collect(runtime.effects) == [
      .open(.web(url)), .open(.text(file)), .open(.text(file)),
      .toast("invalid"), .toast("invalid"), .toast("invalid"), .toast("invalid")
    ])
  }
}
