import Foundation
@testable import Mods
import Testing

@Suite(.timeLimit(.minutes(1)))
struct ModExamplesTests {
  @Test(arguments: [false, true])
  func gitDiffListsFiltersAndShowsARealDiff(fromSubdirectory: Bool) async throws {
    let fixture = try ModExecFixture()
    defer { fixture.remove() }
    let subdirectory = fixture.root.appendingPathComponent("nested directory")
    try FileManager.default.createDirectory(at: subdirectory, withIntermediateDirectories: true)
    let filename = "file with spaces.txt"
    let path = "nested directory/\(filename)"
    let file = subdirectory.appendingPathComponent(filename)
    try await git(["init", "-q"], fixture: fixture)
    try "before\n".write(to: file, atomically: true, encoding: .utf8)
    try await git(["add", "--", path], fixture: fixture)
    try "after\n".write(to: file, atomically: true, encoding: .utf8)

    let cwd = fromSubdirectory ? subdirectory.path : fixture.root.path
    let runtime = try await load("git-diff", fixture: fixture, cwd: cwd)
    let ready = try #require(await runtime.nodes.first { $0.buttonID(path) != nil })
    let input = try #require(ready.allNodes.compactMap(\.inputValue).first)
    await runtime.input(.change, path: input.path, text: "hidden", revision: 1)
    let filtered = await runtime.nodes.first { $0.allNodes.contains { $0.inputValue?.revision == 1 } }
    #expect(filtered?.buttonID(path) == nil)
    await runtime.input(.change, path: input.path, text: "spaces", revision: 2)
    let visible = try #require(await runtime.nodes.first { $0.allNodes.contains { $0.inputValue?.revision == 2 } })
    try await runtime.click(#require(visible.buttonID(path)))
    let diff = await runtime.presentations.first { presentation in
      presentation.overlay?.node.allNodes.contains { node in
        guard case let .code(value, language) = node else { return false }
        return language == .diff && value.contains("-before\n+after")
      } == true
    }
    #expect(diff?.error == nil)
    #expect(diff?.overlay != nil)
    await runtime.close()
  }

  @Test func ghIssuesOpensURLFromFakeCLI() async throws {
    let fixture = try ModExecFixture()
    defer { fixture.remove() }
    try fixture.executable("gh", body: """
    [ "$*" = 'issue list --json number,title,state,url,labels' ] || exit 77
    printf '%s\\n' '[{"number":7,"title":"Review","state":"OPEN","url":"https://example.com/issues/7","labels":[]}]'
    """)
    let runtime = try await load("gh-issues", fixture: fixture)
    await runtime.deliver(.key(id: "open"))
    let label = "#7 Review · OPEN"
    let presentation = try #require(await runtime.presentations.first { $0.overlay?.node.buttonID(label) != nil })
    let handler = try #require(presentation.overlay?.node.buttonID(label))
    await runtime.click(handler)
    let url = try #require(URL(string: "https://example.com/issues/7"))
    #expect(await runtime.effects.first { _ in true } == .open(.web(url)))
    await runtime.close()
  }

  @Test func searchSubmitsThroughFakeRgAndOpensAMatchingFile() async throws {
    let fixture = try ModExecFixture()
    defer { fixture.remove() }
    let file = fixture.root.appendingPathComponent("matches.txt")
    try Data().write(to: file)
    try fixture.executable("rg", body: """
    [ "$#" -eq 3 ] && [ "$1" = '--json' ] && [ "$2" = '--' ] && [ "$3" = '-pattern' ] || exit 77
    printf '%s\\n' '{"type":"match","data":{"path":{"text":"matches.txt"},"line_number":8,"lines":{"text":"hit"}}}'
    """)
    let runtime = try await load("search", fixture: fixture)
    await runtime.deliver(.key(id: "open"))
    let initial = try #require(await runtime.presentations.first { $0.overlay != nil }?.overlay)
    let input = try #require(initial.node.allNodes.compactMap(\.inputValue).first)
    await runtime.input(.change, path: input.path, text: "-pattern", revision: 1, overlayID: initial.id)
    await runtime.input(.submit, path: input.path, text: "-pattern", revision: 2, overlayID: initial.id)
    let label = "matches.txt:8: hit"
    let presentation = try #require(await runtime.presentations.first { $0.overlay?.node.buttonID(label) != nil })
    let handler = try #require(presentation.overlay?.node.buttonID(label))
    await runtime.click(handler)
    #expect(await runtime.effects.first { _ in true } == .open(.text(file)))
    await runtime.close()
  }

  private func git(_ args: [String], fixture: ModExecFixture) async throws {
    let runner = fixture.runner
    let result = try await runner.run(ModExecRequest(program: "git", arguments: args))
    try #require(result.code == 0)
  }

  private func load(_ id: String, fixture: ModExecFixture, cwd: String? = nil) async throws -> ModRuntime {
    let directory = URL(fileURLWithPath: #filePath)
      .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
      .appendingPathComponent("docs/mods/examples/\(id)")
    let manifest = try ModManifest.load(from: directory)
    let source = try String(contentsOf: directory.appendingPathComponent("main.js"), encoding: .utf8)
    let state = ModState(windowId: "w", selectedTabId: "t", tabs: [
      .init(id: "t", title: "First", selected: true, panes: [
        .init(id: "p", cwd: cwd ?? fixture.root.path, focused: true)
      ])
    ])
    let exec = ModExec(programs: manifest.exec, isApproved: { true }, run: { [runner = fixture.runner] request in
      try await runner.run(request)
    })
    let runtime = ModRuntime(modID: id, state: state, timeLimit: .seconds(5), exec: exec)
    await runtime.start(source: source, filename: "\(id)/main.js")
    return runtime
  }
}

extension ModNode {
  fileprivate var allNodes: [ModNode] {
    switch self {
    case let .box(_, _, _, _, children), let .scroll(_, children):
      [self] + children.flatMap(\.allNodes)
    default:
      [self]
    }
  }

  fileprivate var inputValue: ModNode.Input? {
    if case let .input(value) = self { value } else { nil }
  }

  fileprivate func buttonID(_ label: String) -> UInt64? {
    allNodes.lazy.compactMap { node in
      if case let .button(name, id, _) = node, name == label { id } else { nil }
    }.first
  }
}
