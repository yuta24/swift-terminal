@testable import Mods
import Testing

@Suite(.timeLimit(.minutes(1)))
struct ModOverlayTests {
  @Test func keyEventsOpenReplaceAndCloseTheOverlay() async throws {
    let runtime = ModRuntime(modID: "overlay", state: testState(), timeLimit: .seconds(10))
    var presentations = runtime.presentations.makeAsyncIterator()
    await runtime.start(source: """
    "use strict";
    let closed = 0;
    st.render(() => st.text(st.overlay.isOpen + ":" + closed));
    st.on("key", event => {
      switch (event.id) {
        case "open":
          st.overlay.open(state => st.text(state.tabs[0].title), { width: 200, height: 100 });
          if (!st.overlay.isOpen) throw Error("open flag was false");
          break;
        case "replace":
          st.overlay.open(() => st.text("replaced"), { width: 900, height: 700, position: "top" });
          break;
        case "close":
          st.overlay.close();
          if (st.overlay.isOpen) throw Error("open flag was true");
          break;
      }
    });
    st.on("overlayClosed", () => { closed++; st.toast("closed"); });
    """)
    #expect(await presentations.next()?.node == text("false:0"))
    await runtime.deliver(.key(id: "open"))
    let opened = try #require(await presentations.next()?.overlay)
    #expect(opened.node == text("First"))
    #expect(opened.options == .init(width: 200, height: 100, position: .center))
    await runtime.updateState(testState(title: "Changed"))
    #expect(await presentations.next()?.overlay?.node == text("Changed"))
    await runtime.deliver(.key(id: "replace"))
    let replaced = try #require(await presentations.next()?.overlay)
    #expect(replaced.id == opened.id)
    #expect(replaced.node == text("replaced"))
    #expect(replaced.options == .init(width: 800, height: 600, position: .top))
    await runtime.deliver(.key(id: "close"))
    let closed = try #require(await presentations.next())
    #expect(closed.overlay == nil)
    #expect(closed.node == text("false:1"))
    await runtime.deliver(.key(id: "close"))
    await runtime.close()
    #expect(await collect(runtime.effects) == [.toast("closed")])
  }

  @Test(arguments: [false, true])
  func timeoutDiscardsUnpresentedOverlay(_ onStartup: Bool) async throws {
    let runtime = ModRuntime(modID: "interrupted-open", state: testState(), timeLimit: .milliseconds(250))
    var presentations = runtime.presentations.makeAsyncIterator()
    await runtime.start(source: """
    function openAndTimeout() {
      st.overlay.open(() => st.text("late overlay"), { width: 200, height: 100 });
      while (true) {}
    }
    st.render(state => st.text(state.tabs[0].title));
    st.on("state", state => {
      if (state.tabs[0].title === "Changed") st.toast("isOpen:" + st.overlay.isOpen);
    });
    st.on("overlayClosed", () => st.toast("unexpected close"));
    \(onStartup ? "openAndTimeout();" : "st.on('key', openAndTimeout);")
    """)
    if !onStartup { await runtime.deliver(.key(id: "open")) }
    let interrupted = try #require(await presentations.next())
    #expect(interrupted.overlay == nil)
    #expect(interrupted.error == "JavaScript timed out.")

    await runtime.updateState(testState(title: "Changed"))
    let updated = try #require(await presentations.next())
    #expect(updated.node == text("Changed"))
    #expect(updated.overlay == nil)
    #expect(updated.error == nil)
    await runtime.close()
    #expect(await collect(runtime.effects) == [.error("JavaScript timed out."), .toast("isOpen:false")])
  }

  @Test(arguments: ["throw Error('bad overlay');", "while (true) {}"])
  func failedReplacementKeepsPreviousOverlayAndItsButton(_ failure: String) async throws {
    let runtime = ModRuntime(modID: "failed-overlay", state: testState(), timeLimit: .milliseconds(250))
    var presentations = runtime.presentations.makeAsyncIterator()
    await runtime.start(source: """
    st.overlay.open(() => st.button("kept", () => st.toast("old callback")), { width: 200, height: 100 });
    st.on("key", () => {
      st.overlay.open(() => { \(failure) }, { width: 400, height: 300 });
    });
    """)
    let opened = try #require(await presentations.next()?.overlay)
    guard case let .button(_, id, _) = opened.node else {
      Issue.record("Expected an overlay button.")
      await runtime.close()
      return
    }
    await runtime.deliver(.key(id: "replace"))
    let presentation = try #require(await presentations.next())
    #expect(presentation.overlay == opened)
    #expect(presentation.error == (failure.hasPrefix("throw") ? "Error: bad overlay" : "JavaScript timed out."))
    await runtime.click(id)
    await runtime.close()
    #expect(await collect(runtime.effects).contains(.toast("old callback")))
  }

  @Test(arguments: [
    "return makeTree(2048);",
    "let node = st.text('leaf'); for (let i = 0; i < 64; i++) node = st.box({}, node); return node;"
  ])
  func limitsAreIndependentOfThePanel(_ overLimit: String) async throws {
    let runtime = ModRuntime(modID: "overlay-limit", state: testState(), timeLimit: .seconds(10))
    var presentations = runtime.presentations.makeAsyncIterator()
    await runtime.start(source: """
    const makeTree = count => st.box({}, ...Array.from({ length: count }, () => st.text("item")));
    st.render(() => makeTree(2047));
    st.overlay.open(() => makeTree(2047), { width: 200, height: 100 });
    st.on("key", () => st.overlay.open(() => { \(overLimit) }, { width: 200, height: 100 }));
    """)
    let valid = try #require(await presentations.next())
    #expect(valid.node != nil)
    #expect(valid.overlay != nil)
    #expect(valid.error == nil)
    await runtime.deliver(.key(id: "too-large"))
    let invalid = try #require(await presentations.next())
    #expect(invalid.overlay == valid.overlay)
    #expect(invalid.error?.contains("tree is too large") == true)
    await runtime.close()
  }

  @Test func teardownDeliversOverlayClosedOnceBeforeFreeingQuickJS() async throws {
    let runtime = ModRuntime(modID: "overlay-teardown", state: testState(), timeLimit: .seconds(10))
    var presentations = runtime.presentations.makeAsyncIterator()
    await runtime.start(source: """
    st.overlay.open(() => st.text("open"), { width: 200, height: 100 });
    st.on("overlayClosed", () => st.toast(st.overlay.isOpen ? "still open" : "closed"));
    """)
    let overlay = try #require(await presentations.next()?.overlay)
    await runtime.close()
    await runtime.dismissOverlay(overlay.id)
    await runtime.close()
    #expect(await collect(runtime.effects) == [.toast("closed")])
    #expect(await presentations.next()?.overlay == nil)
  }

  @Test func queuedEffectsCannotEvictTheLatestPresentation() throws {
    let updates = ModUpdates()
    updates.send(.presentation(.init(node: text("old"), overlay: nil, error: nil)))
    for index in 0 ..< ModLimits.pendingEffects {
      updates.send(.effect(.toast(String(index))))
    }
    updates.send(.presentation(.init(node: text("new"), overlay: nil, error: nil)))
    updates.send(.effect(.toast("closing cleanup")))
    guard case let .effect(first) = try #require(updates.next()) else {
      Issue.record("Expected the first retained effect.")
      return
    }
    #expect(first == .toast("1"))
    for _ in 2 ..< ModLimits.pendingEffects {
      _ = updates.next()
    }
    guard case let .presentation(presentation) = try #require(updates.next()) else {
      Issue.record("Expected the retained presentation before the last effect.")
      return
    }
    #expect(presentation.node == text("new"))
    guard case let .effect(last) = try #require(updates.next()) else {
      Issue.record("Expected the last effect.")
      return
    }
    #expect(last == .toast("closing cleanup"))
    #expect(updates.next() == nil)
  }

  private func text(_ value: String) -> ModNode {
    .text(value, style: .body, color: .primary)
  }
}
