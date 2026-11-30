import Foundation
@testable import Mods
import Testing

@Suite(.timeLimit(.minutes(1)))
struct ModProgramStatusTests {
  @Test func stateEventAndRenderExposeNullableRootAndNamedRecords() async {
    let runtime = ModRuntime(modID: "status", state: testState(), timeLimit: .seconds(10))
    await runtime.start(source: """
    let eventStatus;
    st.on("state", state => { eventStatus = state.tabs[0].panes[0].status; });
    st.render(state => {
      const status = state.tabs[0].panes[0].status;
      if (status === null) return st.text("empty");
      const root = [status.state, status.kind, status.progress, status.app, status.title, status.message];
      if (!root.every(value => value === null) || !Object.isFrozen(status.records[0])) throw Error("Bad shape");
      if (eventStatus.records[0].state !== "blocked") throw Error("Missing state event");
      const { id, kind, progress, app, title, message } = status.records[0];
      return st.text(`${id}:${kind}:${progress}:${app}:${title}:${message}`);
    });
    """)
    var nodes = runtime.nodes.makeAsyncIterator()
    #expect(await nodes.next() == .text("empty", style: .body, color: .primary))
    let child = ModState.ProgramStatus.Record(id: "job", state: "blocked", kind: "auth", progress: 0)
    await runtime.updateState(ModState(windowId: "w", selectedTabId: "t", tabs: [
      .init(id: "t", title: "First", selected: true, panes: [
        .init(id: "p", cwd: nil, focused: true, status: .init(root: nil, records: [child]))
      ])
    ]))
    await runtime.close()
    #expect(await nodes.next() == .text("job:auth:0:null:null:null", style: .body, color: .primary))
    #expect(await collect(runtime.effects).isEmpty)
  }

  @Test func agentsExampleRendersBlockedFirstAndSelectsItsPane() async throws {
    let folder = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
      .appendingPathComponent("../../docs/mods/examples/agents", isDirectory: true)
    let source = try String(contentsOf: folder.appendingPathComponent("main.js"), encoding: .utf8)
    let working = ModState.ProgramStatus.Record(id: "", state: "working", progress: 35, app: "build", title: "Build")
    let blocked = ModState.ProgramStatus.Record(id: "ask", state: "blocked", kind: "permission", message: "Apply?")
    let state = ModState(windowId: "w", selectedTabId: "t", tabs: [
      .init(id: "t", title: "Builds", selected: true, panes: [
        .init(id: "working", cwd: nil, focused: true, status: .init(root: working, records: [])),
        .init(id: "blocked", cwd: nil, focused: false, status: .init(root: nil, records: [blocked])),
        .init(id: "empty", cwd: nil, focused: false)
      ])
    ])
    let runtime = ModRuntime(modID: "agents", state: state, timeLimit: .seconds(10))
    await runtime.start(source: source)
    var nodes = runtime.nodes.makeAsyncIterator()
    guard case let .box(_, _, _, _, rows) = await nodes.next(), rows.count == 2,
          case let .box(_, _, _, _, first) = rows[0], first.count == 3,
          case let .button(label, handler, _) = first[0],
          case let .box(_, _, _, _, second) = rows[1], second.count == 2 else {
      await runtime.close()
      Issue.record("Expected two pane rows, with the blocked pane first.")
      return
    }
    #expect(label == "Builds · Pane 2")
    #expect(first[1] == .text("● Blocked", style: .body, color: .red))
    #expect(first[2] == .text("Apply?", style: .caption, color: .secondary))
    #expect(second[1] == .text("● Working 35% · build · Build", style: .body, color: .accent))
    await runtime.click(handler)
    await runtime.close()
    #expect(await collect(runtime.effects) == [.run(.selectPane, ["paneId": "blocked"])])
  }
}
