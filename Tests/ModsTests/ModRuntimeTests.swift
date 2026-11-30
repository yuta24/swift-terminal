import Foundation
@testable import Mods
import Synchronization
import Testing

@Suite(.serialized, .timeLimit(.minutes(1)))
struct ModRuntimeTests {
  @Test func renderAndButtonEffects() async {
    let runtime = ModRuntime(modID: "button", state: testState(), timeLimit: .seconds(10))
    var nodes = runtime.nodes.makeAsyncIterator()
    await runtime.start(source: """
    let times = 0;
    st.render(state => st.box({ direction: "row", gap: 3, padding: 5, align: "end" },
      st.text(state.tabs[0].title + " " + times, { style: "mono", color: "accent" }),
      st.button("Open", () => {
        times++;
        st.run("tab.new");
        st.toast("opened");
      })
    ));
    """)
    guard case let .box(direction, gap, padding, align, children) = await nodes.next(),
          children.count == 2,
          case let .button(label, handler, _) = children[1] else {
      Issue.record("Expected a rendered box containing a button.")
      await runtime.close()
      return
    }
    #expect(direction == .row)
    #expect(gap == 3)
    #expect(padding == 5)
    #expect(align == .end)
    #expect(children[0] == .text("First 0", style: .mono, color: .accent))
    #expect(label == "Open")
    await runtime.click(handler)
    await runtime.click(handler)
    await runtime.close()
    guard case let .box(_, _, _, _, updated) = await nodes.next() else {
      Issue.record("Expected a new box after the click.")
      return
    }
    #expect(updated.first == .text("First 1", style: .mono, color: .accent))
    #expect(await collect(runtime.effects) == [.run(.newTab, [:]), .toast("opened")])
  }

  @Test func stateAndCommandEvents() async {
    let runtime = ModRuntime(modID: "events", state: testState(), timeLimit: .seconds(10))
    await runtime.start(source: """
    "use strict";
    let title;
    st.on("state", state => {
      title = state.tabs[0].title;
      if (!Object.isFrozen(state.tabs[0].panes[0]) || state.tabs[0].panes[0].cwd !== null) {
        throw Error("state is not read-only or nullable");
      }
    });
    st.on("commandFinished", event => {
      st.toast(event.paneId + ":" + event.exitCode + ":" + event.durationMs);
    });
    st.render(state => st.text(title + ":" + state.windowId + ":" + state.selectedTabId));
    """)
    await runtime.updateState(testState(title: "Renamed", selected: nil))
    await runtime.deliver(.commandFinished(paneId: "p", exitCode: -2, durationMs: 1.25))
    await runtime.close()
    #expect(await collect(runtime.nodes) == [.text("Renamed:w:null", style: .body, color: .primary)])
    #expect(await collect(runtime.effects) == [.toast("p:-2:1.25")])
  }

  @Test func badRenderKeepsPreviousButtonAndUnknownCommandThrows() async {
    let runtime = ModRuntime(modID: "broken", state: testState(), timeLimit: .seconds(10))
    await runtime.start(source: """
    st.render(state => {
      if (state.tabs[0].title === "Renamed") throw Error("render failed");
      return st.button("Old", () => {
        st.toast("old button ran");
        st.run("shell.exec");
      });
    });
    """)
    await runtime.updateState(testState(title: "Renamed"))
    var nodes = runtime.nodes.makeAsyncIterator()
    guard case let .button(label, handler, _) = await nodes.next() else {
      Issue.record("Expected the previous panel.")
      await runtime.close()
      return
    }
    #expect(label == "Old")
    await runtime.click(handler)
    await runtime.close()
    #expect(await nodes.next() == nil)
    #expect(await collect(runtime.effects) == [
      .error("Error: render failed"), .toast("old button ran"),
      .error("TypeError: Unknown mod command."), .error("Error: render failed")
    ])
  }

  @Test func setTimeoutAndClearTimeout() async {
    let runtime = ModRuntime(modID: "timer", state: testState(), timeLimit: .seconds(10))
    var effects = runtime.effects.makeAsyncIterator()
    await runtime.start(source: """
    let label = "waiting";
    const canceled = setTimeout(() => st.toast("canceled"), 1);
    clearTimeout(canceled);
    setTimeout(() => { label = "ready"; st.toast("fired"); }, 10);
    st.render(() => st.text(label));
    """)
    #expect(await effects.next() == .toast("fired"))
    await runtime.close()
    #expect(await effects.next() == nil)
    #expect(await collect(runtime.nodes) == [.text("ready", style: .body, color: .primary)])
  }

  @Test func rerenderRequestAndMicrotaskShareTheCurrentTurn() async {
    let runtime = ModRuntime(modID: "rerender", state: testState(), timeLimit: .seconds(10))
    var nodes = runtime.nodes.makeAsyncIterator()
    await runtime.start(source: """
    let label = "first";
    st.render(() => {
      const node = st.text(label);
      if (label === "first") Promise.resolve().then(() => { label = "second"; st.rerender(); });
      return node;
    });
    """)
    let initial = await nodes.next()
    let second = ModNode.text("second", style: .body, color: .primary)
    if initial != second {
      #expect(initial == .text("first", style: .body, color: .primary))
      #expect(await nodes.next() == second)
    }
    await runtime.close()
  }

  @Test func memoryLimitRaisesErrorAndRuntimeCanClose() async throws {
    let runtime = ModRuntime(modID: "memory", state: testState(), timeLimit: .seconds(10))
    await runtime.start(source: """
    let retained;
    st.render(state => {
      if (state.tabs[0].title === "Renamed") {
        retained = new Uint8Array(24 * 1024 * 1024);
        const overflow = new Uint8Array(12 * 1024 * 1024);
        return st.text(overflow.length);
      }
      return st.text("old panel");
    });
    """)
    await runtime.updateState(testState(title: "Renamed"))
    await runtime.close()
    let errors = await collect(runtime.effects)
    guard case let .error(message) = try #require(errors.first) else {
      Issue.record("Expected a QuickJS memory error.")
      return
    }
    #expect(message.localizedCaseInsensitiveContains("out of memory"))
    #expect(await collect(runtime.nodes) == [.text("old panel", style: .body, color: .primary)])
  }

  @Test func closeCancelsCallbacksAndReleasesRuntime() async {
    let frees = Mutex(0)
    let runtime = ModRuntime(modID: "close", state: testState(), timeLimit: .seconds(10), didFreeVM: {
      frees.withLock { $0 += 1 }
    })
    await runtime.start(source: """
    const capture = { value: "kept by callbacks" };
    st.on("state", () => {});
    st.on("commandFinished", () => st.toast(capture.value));
    setTimeout(() => st.toast(capture.value), 10_000);
    st.render(() => st.button("Test", () => st.toast(capture.value)));
    """)
    #expect(frees.withLock { $0 } == 0)
    await runtime.close()
    #expect(frees.withLock { $0 } == 1)
    await runtime.close()
    await runtime.deliver(.commandFinished(paneId: "p", exitCode: 0, durationMs: 1))
    await runtime.click(1)
    #expect(await collect(runtime.nodes).count == 1)
    #expect(await collect(runtime.effects).isEmpty)
    #expect(await collect(runtime.presentations).count == 1)
    #expect(frees.withLock { $0 } == 1)
  }

  @Test func exhaustedHeapReportsOutOfMemoryWithoutAnErrorObject() async {
    let runtime = ModRuntime(modID: "exhausted", state: testState(), timeLimit: .seconds(10))
    await runtime.start(source: """
    let nested = {};
    for (let i = 0; i < 1000000; i++) nested = { nested };
    """)
    await runtime.close()
    let effects = await collect(runtime.effects)
    let presentation = await collect(runtime.presentations).first
    #expect(effects == [.error("Out of memory.")])
    #expect(presentation?.error == "Out of memory.")
  }
}

func testState(title: String = "First", selected: String? = "t") -> ModState {
  ModState(windowId: "w", selectedTabId: selected, tabs: [
    .init(id: "t", title: title, selected: selected == "t", panes: [.init(id: "p", cwd: nil, focused: true)])
  ])
}

func collect<Element>(_ stream: AsyncStream<Element>) async -> [Element] {
  var values: [Element] = []
  for await value in stream {
    values.append(value)
  }
  return values
}
