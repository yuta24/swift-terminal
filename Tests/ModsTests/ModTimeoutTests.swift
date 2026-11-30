import Foundation
@testable import Mods
import Synchronization
import Testing

@Suite(.serialized, .timeLimit(.minutes(1)))
struct ModTimeoutTests {
  private let timeout: Duration = .milliseconds(250)

  @Test func initialScriptIsInterrupted() async {
    let runtime = ModRuntime(modID: "top-level", state: testState())
    let started = ContinuousClock.now
    await runtime.start(source: "while (true) {}")
    let duration = started.duration(to: .now)
    await runtime.close()
    #expect(duration >= .milliseconds(90))
    #expect(duration < .seconds(3))
    #expect(await collect(runtime.effects) == [.error("JavaScript timed out.")])
  }

  @Test func threeConsecutiveRenderTimeoutsStopTheMod() async {
    let frees = Mutex(0)
    let runtime = ModRuntime(modID: "render", state: testState(), timeLimit: timeout, didFreeVM: {
      frees.withLock { $0 += 1 }
    })
    await runtime.start(source: """
    st.render(state => {
      if (state.tabs[0].title.startsWith("Loop")) while (true) {}
      return st.text(state.tabs[0].title);
    });
    """)
    for number in 1 ... 3 {
      await runtime.updateState(testState(title: "Loop \(number)"))
    }
    #expect(frees.withLock { $0 } == 1)
    await runtime.updateState(testState(title: "Should not render"))
    await runtime.close()
    #expect(await collect(runtime.nodes) == [.text("First", style: .body, color: .primary)])
    #expect(await collect(runtime.effects) == [
      .error("JavaScript timed out."), .error("JavaScript timed out."),
      .error("Mod stopped after 3 consecutive timeouts. Reload Mods to restart it.")
    ])
  }

  @Test func clickTimeoutKeepsHandlerUntilStop() async {
    let runtime = ModRuntime(modID: "button-loop", state: testState(), timeLimit: timeout)
    var nodes = runtime.nodes.makeAsyncIterator()
    await runtime.start(source: """
    st.render(() => st.button("Loop", () => {
      st.toast("entered");
      while (true) {}
    }));
    """)
    guard case let .button(_, id, _) = await nodes.next() else {
      Issue.record("Expected a button.")
      await runtime.close()
      return
    }
    for _ in 1 ... 4 {
      await runtime.click(id)
    }
    await runtime.close()
    #expect(await nodes.next() == nil)
    #expect(await collect(runtime.effects) == [
      .toast("entered"), .error("JavaScript timed out."),
      .toast("entered"), .error("JavaScript timed out."),
      .toast("entered"), .error("Mod stopped after 3 consecutive timeouts. Reload Mods to restart it.")
    ])
  }

  @Test func timerTimeoutStopsAndCancelsScheduledCallbacks() async {
    let runtime = ModRuntime(modID: "timer-loop", state: testState(), timeLimit: timeout)
    var effects = runtime.effects.makeAsyncIterator()
    await runtime.start(source: """
    function loop() {
      setTimeout(loop, 1);
      while (true) {}
    }
    setTimeout(loop, 10);
    st.render(() => st.text("still visible"));
    """)
    #expect(await effects.next() == .error("JavaScript timed out."))
    #expect(await effects.next() == .error("JavaScript timed out."))
    if case let .error(message) = await effects.next() {
      #expect(message.contains("stopped"))
    } else {
      Issue.record("Expected the stop error.")
    }
    await runtime.close()
    #expect(await effects.next() == nil)
    #expect(await collect(runtime.nodes) == [.text("still visible", style: .body, color: .primary)])
  }

  @Test func successfulCallResetsTimeoutStreak() async {
    let runtime = ModRuntime(modID: "event-loop", state: testState(), timeLimit: timeout)
    await runtime.start(source: """
    st.on("commandFinished", event => {
      if (event.exitCode === 1) while (true) {}
      st.toast("finished");
    });
    """)
    for code: Int16 in [1, 1, 0, 1, 0] {
      await runtime.deliver(.commandFinished(paneId: "p", exitCode: code, durationMs: 1))
    }
    await runtime.close()
    #expect(await collect(runtime.effects) == [
      .error("JavaScript timed out."), .error("JavaScript timed out."), .toast("finished"),
      .error("JavaScript timed out."), .toast("finished")
    ])
  }

  @Test(arguments: [
    """
    Promise.resolve().then(() => { while (true) {} });
    return st.text("unfinished");
    """,
    """
    return Object.defineProperty(st.text("unfinished"), "props", {
      get() { while (true) {} }
    });
    """,
  ])
  func promiseJobAndNodeGetterAreInterrupted(_ body: String) async {
    let runtime = ModRuntime(modID: "render-loop", state: testState(), timeLimit: timeout)
    await runtime.start(source: """
    st.render(state => {
      if (state.tabs[0].title === "First") return st.text("last good panel");
      \(body)
    });
    """)
    await runtime.updateState(testState(title: "Loop"))
    await runtime.close()
    #expect(await collect(runtime.effects) == [.error("JavaScript timed out.")])
    #expect(await collect(runtime.nodes) == [.text("last good panel", style: .body, color: .primary)])
  }
}
