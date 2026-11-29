import Foundation
import Mods
import Observation
import Synchronization
import Testing

@MainActor
@Suite(.timeLimit(.minutes(1)))
struct ModHostTests {
  @Test func runCommandsReachOnlyThePanelWindow() async throws {
    let model = WindowModel()
    let other = WindowModel()
    let original = try #require(model.selectedSessionID)
    let host = makeHost(for: model)
    defer { host.close() }
    try await host.apply(snapshot("""
    st.render(() => st.button("New", () => st.run("tab.new")));
    """))
    try #require(await eventually { host.panels.first?.node != nil })
    let panel = try #require(host.panels.first)
    guard case let .button(_, newTab) = panel.node else {
      Issue.record("Expected a new tab button.")
      return
    }
    host.click(newTab, panel: panel)
    try #require(await eventually { model.sessions.count == 2 })
    #expect(model.selectedSessionID != original)

    let selected = try #require(model.selectedSessionID)
    try await host.apply(snapshot("""
    st.run("tab.select", { tabId: "\(original)" });
    st.run("pane.split", { direction: "down" });
    st.run("pane.focus", { direction: "up" });
    st.run("tab.close", { tabId: "\(selected)" });
    st.render(() => st.text("ready"));
    """))
    try #require(await eventually { model.splitTrees[original]?.allLeafIDs.count == 2 && model.sessions.count == 1 })
    #expect(model.selectedSessionID == original)
    #expect(model.focusedLeaf(for: original) == original)
    #expect(other.sessions.count == 1)
    #expect(other.splitTrees.isEmpty)
  }

  @Test func stateIsCoalescedAndCommandFinishedBecomesAnEvent() async throws {
    let model = WindowModel()
    let pane = try #require(model.selectedSessionID)
    let host = makeHost(for: model)
    defer { host.close() }
    try await host.apply(snapshot("""
    let calls = 0;
    let last = "";
    st.on("state", () => { calls++; });
    st.on("commandFinished", event => {
      last = event.paneId + ":" + event.exitCode + ":" + event.durationMs;
    });
    st.render(state => {
      const tab = state.tabs[0];
      const pane = tab.panes[0];
      return st.text([
        state.windowId, state.selectedTabId, tab.title, tab.selected, pane.cwd, pane.focused, calls, last
      ].join("|"));
    });
    """))
    let prefix = "\(model.id)|\(pane)|"
    try #require(await eventually { label(host) == prefix + "Terminal 1|true||true|1|" })
    model.updateTitle("Intermediate", for: pane)
    model.updatePwd("/tmp/mod-test", for: pane)
    model.updateTitle("Renamed", for: pane)
    try #require(await eventually { label(host) == prefix + "Renamed|true|/tmp/mod-test|true|2|" })
    model.handleCommandFinished(exitCode: 7, duration: 2_500_000, for: pane)
    try #require(await eventually {
      label(host) == prefix + "Renamed|true|/tmp/mod-test|true|2|\(pane):7:2.5"
    })
  }

  @Test func reloadIgnoresClicksAndOutputFromTheOldRuntime() async throws {
    let model = WindowModel()
    let host = makeHost(for: model)
    defer { host.close() }
    try await host.apply(snapshot("""
    st.render(() => st.button("Old", () => { st.run("tab.new"); st.toast("old click"); }));
    setTimeout(() => { st.run("tab.new"); st.toast("old timer"); }, 300);
    """))
    try #require(await eventually { host.panels.first?.node != nil })
    let old = try #require(host.panels.first)
    guard case let .button(_, handler) = old.node else {
      Issue.record("Expected the old button.")
      return
    }
    let replacement = try await snapshot("""
    st.render(() => st.text("new panel"));
    setTimeout(() => st.toast("new timer"), 400);
    """)
    host.click(handler, panel: old)
    host.apply(replacement)
    host.click(handler, panel: old)
    try #require(await eventually { label(host) == "new panel" })
    try #require(await eventually { host.toast == "new timer" })
    #expect(model.sessions.count == 1)
    #expect(host.panels.first?.error == nil)
  }

  @Test func existingSettingsEnableModsAndTheToggleRoundTrips() throws {
    let prior = try JSONDecoder().decode(SettingsSnapshot.self, from: Data(#"{"version":1}"#.utf8))
    let settings = AppSettings(from: prior)
    #expect(settings.loadMods)
    settings.loadMods = false
    let data = try JSONEncoder().encode(settings.snapshot())
    let saved = try JSONDecoder().decode(SettingsSnapshot.self, from: data)
    #expect(AppSettings(from: saved).loadMods == false)
  }

  @Test func latestStateAndBoundedActionsWaitInArrivalOrder() {
    let buffer = ModInputBuffer()
    let model = WindowModel()
    buffer.send(.state(model.modState))
    for number in 0 ..< ModLimits.pendingActions {
      buffer.send(.click(UInt64(number)))
    }
    model.addSession()
    let latest = model.modState
    buffer.send(.state(latest))
    let event = ModEvent.commandFinished(paneId: "p", exitCode: 0, durationMs: 1)
    buffer.send(.event(event))
    buffer.send(.click(255))

    var received: [ModInputBuffer.Input] = []
    while let input = buffer.next() {
      received.append(input)
    }
    let remaining: [ModInputBuffer.Input] = (2 ..< ModLimits.pendingActions).map { .click(UInt64($0)) }
    #expect(received == remaining + [.state(latest), .event(event), .click(255)])
    buffer.finish()
    buffer.send(.event(event))
    #expect(buffer.next() == nil)
  }

  @Test func successfulRenderClearsPanelErrorWithoutChangingPanelLayout() async throws {
    let model = WindowModel()
    let pane = try #require(model.selectedSessionID)
    let host = makeHost(for: model)
    defer { host.close() }
    try await host.apply(snapshot("""
    st.render(state => {
      const title = state.tabs[0].title;
      if (title === "Broken") throw Error("broken render");
      return st.text(title);
    });
    """))
    try #require(await eventually { label(host) == "Terminal 1" })
    let panel = try #require(host.panels.first)
    let layoutChanged = Mutex(false)
    withObservationTracking {
      _ = host.panels
    } onChange: {
      layoutChanged.withLock { $0 = true }
    }

    model.updateTitle("Broken", for: pane)
    try #require(await eventually { panel.error == "Error: broken render" })
    #expect(label(host) == "Terminal 1")
    model.updateTitle("Recovered", for: pane)
    try #require(await eventually { label(host) == "Recovered" && panel.error == nil })
    #expect(host.panels.first === panel)
    #expect(!layoutChanged.withLock { $0 })
  }

  private func makeHost(for model: WindowModel) -> ModHost {
    let host = ModHost(model: model, timeLimit: .seconds(10))
    model.modHost = host
    return host
  }

  private func label(_ host: ModHost) -> String? {
    guard case let .text(text, _, _) = host.panels.first?.node else { return nil }
    return text
  }

  private func eventually(_ predicate: () -> Bool) async -> Bool {
    let deadline = ContinuousClock.now.advanced(by: .seconds(5))
    while !predicate(), ContinuousClock.now < deadline {
      try? await Task.sleep(for: .milliseconds(10))
    }
    return predicate()
  }

  private func snapshot(_ source: String) async throws -> ModLoader.Snapshot {
    let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
      .deletingLastPathComponent().deletingLastPathComponent()
      .appendingPathComponent(".build/mod-host-\(UUID())")
    defer { try? FileManager.default.removeItem(at: root) }
    let directory = root.appendingPathComponent("fixture")
    try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    let manifest = #"{"id":"fixture","name":"Test mod","api":1,"place":"right","size":100}"#
    try manifest.write(to: directory.appendingPathComponent("mod.json"), atomically: true, encoding: .utf8)
    try source.write(to: directory.appendingPathComponent("main.js"), atomically: true, encoding: .utf8)
    let loader = ModLoader(directory: root)
    var snapshots = loader.snapshots.makeAsyncIterator()
    await loader.reload()
    await loader.close()
    let snapshot = try #require(await snapshots.next())
    #expect(snapshot.issues.isEmpty)
    return snapshot
  }
}
