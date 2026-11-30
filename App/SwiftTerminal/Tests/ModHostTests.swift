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
    guard case let .button(_, newTab, _) = panel.node else {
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
    guard case let .button(_, handler, _) = old.node else {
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

  func makeHost(for model: WindowModel) -> ModHost {
    let host = ModHost(model: model, timeLimit: .seconds(10))
    model.modHost = host
    return host
  }

  func label(_ host: ModHost) -> String? {
    guard case let .text(text, _, _, _) = host.panels.first?.node else { return nil }
    return text
  }

  func eventually(_ predicate: () -> Bool) async -> Bool {
    let deadline = ContinuousClock.now.advanced(by: .seconds(5))
    while !predicate(), ContinuousClock.now < deadline {
      try? await Task.sleep(for: .milliseconds(10))
    }
    return predicate()
  }

  func snapshot(_ source: String) async throws -> ModLoader.Snapshot {
    try await snapshot([Fixture(id: "fixture", source: source)])
  }

  func snapshot(_ fixtures: [Fixture]) async throws -> ModLoader.Snapshot {
    let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
      .deletingLastPathComponent().deletingLastPathComponent()
      .appendingPathComponent(".build/mod-host-\(UUID())")
    defer { try? FileManager.default.removeItem(at: root) }
    for fixture in fixtures {
      let directory = root.appendingPathComponent(fixture.id)
      try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
      try fixture.manifest.write(
        to: directory.appendingPathComponent("mod.json"), atomically: true, encoding: .utf8
      )
      try fixture.source.write(to: directory.appendingPathComponent("main.js"), atomically: true, encoding: .utf8)
    }
    let loader = ModLoader(directory: root)
    var snapshots = loader.snapshots.makeAsyncIterator()
    await loader.reload()
    await loader.close()
    let snapshot = try #require(await snapshots.next())
    #expect(snapshot.issues.isEmpty)
    return snapshot
  }
}

extension ModHostTests {
  struct Fixture {
    let id: String
    var source = ""
    var place = "right"
    var keys: [String] = []
    var exec: [String] = []

    var manifest: String {
      let keys = keys.enumerated().map { index, key in
        #"{"id":"key-\#(index)","title":"\#(id) \#(index)","key":"\#(key)"}"#
      }.joined(separator: ",")
      let programs = exec.map { #""\#($0)""# }.joined(separator: ",")
      return """
      {"id":"\(id)","name":"\(id)","api":1,"place":"\(place)","size":100,"keys":[\(keys)],"exec":[\(programs)]}
      """
    }
  }
}

extension ModHostTests {
  @Test func keyConflictsKeepAppShortcutsAndTheFirstModID() async throws {
    let scripts = try await snapshot([
      Fixture(id: "zeta", keys: ["cmd+shift+p", "cmd+0", "cmd+shift+return"]),
      Fixture(id: "alpha", keys: ["shift+cmd+P", "cmd+alt+left", "cmd+c", "cmd+ctrl+f12"])
    ]).scripts
    let library = ModLibrary(directory: URL(fileURLWithPath: #filePath))
    library.apply(ModLoader.Snapshot(scripts: Array(scripts.reversed())))
    #expect(library.snapshot?.scripts.count == 2)
    #expect(library.keyBindings.map(\.title) == ["alpha 0", "alpha 3"])
    let errors = library.keyConflicts.map(\.message)
    #expect(errors.count == 5)
    #expect(errors.count(where: { $0.contains("app menu shortcut") }) == 4)
    #expect(errors.contains { $0.contains("key 'key-0' in 'alpha'") })
  }

  @Test func menuBindingDeliversOnlyToTheProvidedKeyWindow() async throws {
    let first = WindowModel()
    let second = WindowModel()
    let firstHost = makeHost(for: first)
    let secondHost = makeHost(for: second)
    defer { firstHost.close()
      secondHost.close()
    }
    let loaded = try await snapshot([
      Fixture(id: "fixture", source: """
      st.on("key", event => st.overlay.open(state => st.text(event.id + ":" + state.windowId),
        { width: 200, height: 100 }));
      """, place: "none", keys: ["cmd+shift+p"])
    ])
    let library = ModLibrary(directory: URL(fileURLWithPath: #filePath))
    library.apply(loaded)
    firstHost.apply(loaded)
    secondHost.apply(loaded)
    let binding = try #require(library.keyBindings.first)
    binding.deliver(to: nil)
    binding.deliver(to: second)
    try #require(await eventually { secondHost.overlay != nil })
    #expect(firstHost.overlay == nil)
    #expect(secondHost.panels.isEmpty)
    #expect(secondHost.overlay?.content.node == .text("key-0:\(second.id)", style: .body, color: .primary))
  }

  @Test func replacingAnOverlayClosesThePreviousOwnerOnce() async throws {
    let model = WindowModel()
    let host = makeHost(for: model)
    defer { host.close() }
    let source = """
    let closures = 0;
    st.on("key", () => st.overlay.open(() => st.text("Overlay"), { width: 200, height: 100 }));
    st.on("overlayClosed", () => { closures++; });
    st.render(() => st.text(String(closures)));
    """
    try await host.apply(snapshot([
      Fixture(id: "alpha", source: source, keys: ["cmd+shift+p"]),
      Fixture(id: "beta", source: source, keys: ["cmd+shift+b"])
    ]))
    host.key(modID: "alpha", keyID: "key-0")
    try #require(await eventually { host.overlay?.modID == "alpha" })
    let previous = try #require(host.overlay?.content.id)
    host.key(modID: "beta", keyID: "key-0")
    try #require(await eventually { host.overlay?.modID == "beta" && label(host) == "1" })
    host.dismissOverlay(previous)
    host.key(modID: "beta", keyID: "key-0")
    #expect(host.overlay?.modID == "beta")
    host.key(modID: "alpha", keyID: "key-0")
    try #require(await eventually {
      host.overlay?.modID == "alpha" && host.panels.last?.node == .text("1", style: .body, color: .primary)
    })
    #expect(host.overlay?.content.id != previous)
    #expect(label(host) == "1")
  }

  @Test func dismissingRestoresThePreviousPaneWithoutChangingTheTerminalModel() async throws {
    let model = WindowModel()
    let host = makeHost(for: model)
    defer { host.close() }
    let tab = try #require(model.selectedSessionID)
    model.runModCommand(.splitPane, args: ["direction": "down"])
    let pane = model.focusedLeaf(for: tab)
    var restored: [ModHost.Pane] = []
    var suspended = 0
    host.suspendTerminalFocus = { suspended += 1 }
    host.restoreTerminalFocus = { restored.append($0) }
    try await host.apply(snapshot("""
    let closed = 0;
    st.overlay.open(() => st.text("Overlay"), { width: 200, height: 100 });
    st.on("overlayClosed", () => closed++);
    st.render(() => st.text(String(closed)));
    """))
    let layoutChanged = Mutex(false)
    withObservationTracking {
      _ = model.selectedSessionID
      _ = model.focusedLeafIDs
      _ = host.panels
    } onChange: {
      layoutChanged.withLock { $0 = true }
    }
    try #require(await eventually { host.overlay != nil })
    let overlay = try #require(host.overlay?.content)
    #expect(host.capturesFocus)
    #expect(suspended == 1)
    let view = ModOverlayContent(host: host, overlay: overlay)
    view.dismiss()
    view.dismiss()
    try #require(await eventually { label(host) == "1" })
    #expect(host.overlay == nil)
    #expect(!host.capturesFocus)
    #expect(restored == [ModHost.Pane(tab: tab, leaf: pane)])
    #expect(!layoutChanged.withLock { $0 })
  }

  @Test func overlayButtonKeepsTheSelectedTabWhenClosing() async throws {
    let model = WindowModel()
    let host = makeHost(for: model)
    defer { host.close() }
    let first = try #require(model.selectedSessionID)
    model.addSession()
    let second = try #require(model.selectedSessionID)
    model.runModCommand(.splitPane, args: ["direction": "down"])
    let secondPane = model.focusedLeaf(for: second)
    model.selectSession(first)
    var restored: ModHost.Pane?
    host.restoreTerminalFocus = { restored = $0 }
    try await host.apply(snapshot("""
    st.overlay.open(() => st.button("Select", () => {
      st.run("tab.select", { tabId: "\(second)" });
      st.overlay.close();
    }), { width: 200, height: 100 });
    """))
    try #require(await eventually { host.overlay != nil })
    let overlay = try #require(host.overlay?.content)
    guard case let .button(_, handler, _) = overlay.node else {
      Issue.record("Expected an overlay button.")
      return
    }
    host.click(handler, overlay: overlay.id)
    try #require(await eventually { host.overlay == nil })
    #expect(model.selectedSessionID == second)
    #expect(restored == .init(tab: second, leaf: secondPane))
  }

  @Test func reloadClearsTheOldOverlayAndWindowCloseClearsTheNewOne() async throws {
    let model = WindowModel()
    let host = makeHost(for: model)
    defer { host.close() }
    var restored = 0
    host.restoreTerminalFocus = { _ in restored += 1 }
    let old = try await snapshot("""
    st.overlay.open(() => st.text("Old"), { width: 200, height: 100 });
    st.on("overlayClosed", () => st.toast("old"));
    """)
    let replacement = try await snapshot("""
    st.overlay.open(() => st.text("New"), { width: 200, height: 100 });
    """)
    host.apply(old)
    try #require(await eventually { host.overlay != nil })
    let oldID = host.overlay?.content.id
    host.apply(replacement)
    #expect(host.overlay == nil)
    #expect(restored == 1)
    try #require(await eventually {
      host.overlay?.content.node == .text("New", style: .body, color: .primary)
    })
    #expect(host.overlay?.content.id != oldID)
    #expect(host.toast == nil)
    host.close()
    #expect(host.overlay == nil)
    #expect(!host.capturesFocus)
    #expect(restored == 1)
  }

  @Test func timeoutStopsTheOwnerAndClosesItsOverlay() async throws {
    let model = WindowModel()
    let tab = try #require(model.selectedSessionID)
    let host = ModHost(model: model, timeLimit: .milliseconds(250))
    model.modHost = host
    defer { host.close() }
    try await host.apply(snapshot("""
    st.overlay.open(state => {
      const title = state.tabs[0].title;
      if (title.startsWith("Loop")) {
        st.toast(title);
        while (true) {}
      }
      return st.text("starting");
    }, { width: 200, height: 100 });
    let closes = 0;
    st.on("overlayClosed", () => st.toast("closed:" + ++closes));
    """))
    try #require(await eventually { host.overlay != nil })
    for attempt in 1 ... 3 {
      let title = "Loop \(attempt)"
      model.updateTitle(title, for: tab)
      try #require(await eventually { host.toast == title || host.toast == "closed:1" })
    }
    try #require(await eventually { host.overlay == nil && host.toast == "closed:1" })
    #expect(host.error(for: "fixture")?.contains("Mod stopped") == true)
    #expect(!host.capturesFocus)
  }
}
