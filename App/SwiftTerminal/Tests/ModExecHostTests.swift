import Darwin
import Foundation
import Mods
import Testing

extension ModHostTests {
  @Test func execApprovalsRoundTripAndChangesRequireApprovalAgain() async throws {
    let root = try execTestDirectory()
    defer { try? FileManager.default.removeItem(at: root) }
    let first = try #require(await snapshot([Fixture(id: "exec", exec: ["rg"])]).scripts.first?.manifest)
    let changed = try #require(await snapshot([Fixture(id: "exec", exec: ["rg", "gh"])]).scripts.first?.manifest)
    let settings = AppSettings()
    #expect(settings.snapshot().modExecApprovals == nil)
    #expect(settings.takeExecNotice(for: [first])?.contains("Settings → Mods") == true)
    #expect(settings.takeExecNotice(for: [first]) == nil)
    settings.setExecApproval(true, for: first)
    SettingsStore.save(settings.snapshot(), in: root)

    let restored = try AppSettings(from: #require(SettingsStore.load(from: root)))
    #expect(restored.modExecGate.allows(first))
    #expect(!restored.modExecGate.allows(changed))
    #expect(restored.takeExecNotice(for: [first]) == nil)
    #expect(restored.reconcileExecDeclarations([changed]))
    #expect(!restored.isExecApproved(first))
    #expect(restored.takeExecNotice(for: [changed]) != nil)
    restored.setExecApproval(true, for: changed)
    #expect(restored.isExecApproved(changed))
    restored.setExecApproval(false, for: changed)
    #expect(!restored.modExecGate.allows(changed))
  }

  @Test func reloadForgetsRemovedModsAndKeepsRecordsForInstalledModsWithErrors() async throws {
    let scripts = try await snapshot([Fixture(id: "removed", exec: ["rg"]), Fixture(id: "kept", exec: ["gh"])]).scripts
    let removed = try #require(scripts.first { $0.manifest.id == "removed" }?.manifest)
    let kept = try #require(scripts.first { $0.manifest.id == "kept" }?.manifest)
    let settings = AppSettings()
    #expect(settings.takeExecNotice(for: [removed, kept]) != nil)
    settings.setExecApproval(true, for: removed)
    settings.setExecApproval(true, for: kept)

    #expect(!settings.reconcileExecDeclarations([], installedIDs: nil))
    #expect(settings.modExecGate.allows(removed))
    #expect(settings.reconcileExecDeclarations([], installedIDs: [kept.id]))
    #expect(!settings.modExecGate.allows(removed))
    #expect(settings.modExecGate.allows(kept))
    #expect(settings.snapshot().modExecNotices?[removed.id] == nil)
    #expect(settings.snapshot().modExecNotices?[kept.id] == kept.exec)
    #expect(settings.takeExecNotice(for: [removed]) != nil)
  }

  @Test func libraryReloadPersistsCleanupFromTheLoaderScan() async throws {
    let root = try execTestDirectory()
    defer { try? FileManager.default.removeItem(at: root) }
    let mods = root.appendingPathComponent("mods")
    let removed = Fixture(id: "removed", exec: ["rg"])
    let kept = Fixture(id: "kept", exec: ["gh"])
    try install(removed, in: mods)
    try install(kept, in: mods)

    let settings = AppSettings()
    let library = ModLibrary(directory: mods, saveSettings: { SettingsStore.save($0, in: root) })
    library.setEnabled(true, settings: settings)
    defer { library.setEnabled(false) }
    try #require(await eventually { library.snapshot?.scripts.count == 2 })
    let manifests = try #require(library.snapshot?.scripts.map(\.manifest))
    try #require(settings.takeExecNotice(for: manifests) != nil)
    for manifest in manifests {
      settings.setExecApproval(true, for: manifest)
    }
    SettingsStore.save(settings.snapshot(), in: root)

    try FileManager.default.removeItem(at: mods.appendingPathComponent(removed.id))
    try FileManager.default.removeItem(at: mods.appendingPathComponent(kept.id).appendingPathComponent("main.js"))
    library.reload()
    try #require(await eventually {
      library.snapshot?.installedIDs == [kept.id] && library.snapshot?.issues.first?.id == kept.id
    })
    let saved = try #require(SettingsStore.load(from: root))
    #expect(saved.modExecApprovals == [kept.id: kept.exec])
    #expect(saved.modExecNotices == [kept.id: kept.exec])

    try install(removed, in: mods)
    library.reload()
    try #require(await eventually { library.snapshot?.scripts.first?.manifest.id == removed.id })
    let replacement = try #require(library.snapshot?.scripts.first?.manifest)
    #expect(!settings.modExecGate.allows(replacement))
    #expect(settings.takeExecNotice(for: [replacement]) != nil)
  }

  private func install(_ fixture: Fixture, in mods: URL) throws {
    let directory = mods.appendingPathComponent(fixture.id)
    try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    try fixture.manifest.write(to: directory.appendingPathComponent("mod.json"), atomically: true, encoding: .utf8)
    try fixture.source.write(to: directory.appendingPathComponent("main.js"), atomically: true, encoding: .utf8)
  }

  @Test func execUsesTheCurrentFocusedPaneAndAnExplicitDirectoryWins() async throws {
    let root = try execTestDirectory()
    defer { try? FileManager.default.removeItem(at: root) }
    let other = root.appendingPathComponent("other pane")
    try FileManager.default.createDirectory(at: other, withIntermediateDirectories: true)
    try installFakeRg("printf '%s' \"$PWD\"", at: root)
    let model = WindowModel()
    let tab = try #require(model.selectedSessionID)
    let original = model.focusedLeaf(for: tab)
    model.updatePwd(root.path, for: original)
    model.runModCommand(.splitPane, args: ["direction": "right"])
    let split = model.focusedLeaf(for: tab)
    try #require(split != original)
    model.updatePwd(other.path, for: split)
    model.selectPane(original)
    let host = execTestHost(model, at: root)
    defer { host.close() }
    let loaded = try await snapshot([Fixture(id: "exec", source: """
    st.render(() => st.button("Check", async () => {
      const here = await st.exec("rg", []);
      const explicit = await st.exec("rg", [], { cwd: \(jsLiteral(root.path)) });
      st.toast(here.stdout + "|" + explicit.stdout);
    }));
    """, exec: ["rg"])])
    let settings = approvedSettings(for: loaded)
    host.apply(loaded, settings: settings)
    try #require(await eventually { host.panels.first?.node != nil })
    let panel = try #require(host.panels.first)
    guard case let .button(_, id, _) = panel.node else {
      Issue.record("Expected a button.")
      return
    }
    model.selectPane(split)
    host.click(id, panel: panel)
    #expect(await eventually { host.toast == other.path + "|" + root.path })
  }

  @Test func reloadCancelsExecutablesAndTheirChildren() async throws {
    let root = try execTestDirectory()
    defer { try? FileManager.default.removeItem(at: root) }
    let pidFile = root.appendingPathComponent("pids")
    try installFakeRg("""
    trap '' TERM
    (trap '' TERM; exec /bin/sleep 120) &
    printf '%s %s\\n' "$$" "$!" > "$1"
    wait
    """, at: root)
    let model = WindowModel()
    let host = execTestHost(model, at: root)
    defer { host.close() }
    let script = try "st.exec('rg', [\(jsLiteral(pidFile.path))], { timeout: 60000 });"
    let old = try await snapshot([Fixture(id: "exec", source: script, exec: ["rg"])])
    let settings = approvedSettings(for: old)
    let replacement = try await snapshot([Fixture(
      id: "exec",
      source: "st.render(() => st.text('new'));",
      exec: ["rg"]
    )])
    host.apply(old, settings: settings)
    var pids: [Int32] = []
    try #require(await eventually {
      let contents = try? String(contentsOf: pidFile, encoding: .utf8)
      guard let contents, contents.hasSuffix("\n") else { return false }
      pids = contents.split(whereSeparator: \.isWhitespace).compactMap { Int32($0) }
      return pids.count == 2 && pids.allSatisfy { $0 > 0 }
    })
    #expect(pids.allSatisfy { kill($0, 0) == 0 })
    host.apply(replacement, settings: settings)
    #expect(await eventually { pids.allSatisfy { kill($0, 0) == -1 && errno == ESRCH } })
    #expect(await eventually { label(host) == "new" })
  }

  @Test func inputChangesAndSubmitReachTheAppHostInOrder() async throws {
    let model = WindowModel()
    let host = makeHost(for: model)
    defer { host.close() }
    try await host.apply(snapshot("""
    let value = "";
    st.render(() => st.input({
      value,
      onChange: text => { value = text; },
      onSubmit: text => st.toast(value + "|" + text)
    }));
    """))
    try #require(await eventually { host.panels.first?.node != nil })
    let panel = try #require(host.panels.first)
    guard case let .input(input) = panel.node else {
      Issue.record("Expected an input.")
      return
    }
    host.input(.input(.change, path: input.path, text: "にほん", revision: 1, overlayID: nil), panel: panel)
    host.input(.input(.change, path: input.path, text: "日本", revision: 2, overlayID: nil), panel: panel)
    host.input(.input(.submit, path: input.path, text: "日本", revision: 3, overlayID: nil), panel: panel)
    #expect(await eventually { host.toast == "日本|日本" })
    #expect(await eventually {
      if case let .input(rendered) = panel.node { rendered.value == "日本" && rendered.revision == 3 } else { false }
    })
  }

  @Test func dismissingPanelInputRestoresThePreviousPane() throws {
    let model = WindowModel()
    let host = makeHost(for: model)
    let tab = try #require(model.selectedSessionID)
    let first = model.focusedLeaf(for: tab)
    let previous = try #require(host.focusedPane)
    model.runModCommand(.splitPane, args: ["direction": "right"])
    #expect(model.focusedLeaf(for: tab) != first)
    var restored: ModHost.Pane?
    host.restoreTerminalFocus = { restored = $0 }
    host.dismissPanelInput(returningTo: previous)
    #expect(model.focusedLeaf(for: tab) == first)
    #expect(restored == previous)
  }

  @Test func overlayEscapeLetsTheInputMethodCancelMarkedTextFirst() {
    #expect(ModOverlayKeyAction.resolve("日", modifiers: [], editingInput: true) == .forward)
    #expect(ModOverlayKeyAction.resolve("\u{1B}", modifiers: [], editingInput: true, markedText: true) == .forward)
    #expect(ModOverlayKeyAction.resolve("\u{1B}", modifiers: [], editingInput: true) == .dismiss)
    #expect(ModOverlayKeyAction.resolve("日", modifiers: []) == .consume)
  }

  private func execTestHost(_ model: WindowModel, at root: URL) -> ModHost {
    let runner = ModProcessRunner(environment: ["PATH": root.path, "HOME": root.path], home: root.path)
    let host = ModHost(model: model, timeLimit: .seconds(5), runner: runner)
    model.modHost = host
    return host
  }

  private func execTestDirectory() throws -> URL {
    let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
      .deletingLastPathComponent().deletingLastPathComponent()
      .appendingPathComponent(".build/mod-host-exec-\(UUID())")
    try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    return root
  }

  private func installFakeRg(_ body: String, at root: URL) throws {
    let executable = root.appendingPathComponent("rg")
    try ("#!/bin/sh\n" + body + "\n").write(to: executable, atomically: true, encoding: .utf8)
    try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: executable.path)
  }

  private func approvedSettings(for snapshot: ModLoader.Snapshot) -> AppSettings {
    let settings = AppSettings()
    for script in snapshot.scripts {
      settings.setExecApproval(true, for: script.manifest)
    }
    return settings
  }

  private func jsLiteral(_ value: String) throws -> String {
    try #require(String(data: JSONEncoder().encode(value), encoding: .utf8))
  }
}
