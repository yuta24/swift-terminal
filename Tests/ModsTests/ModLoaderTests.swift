import Foundation
import Mods
import Testing

@Suite(.timeLimit(.minutes(1)))
struct ModLoaderTests {
  @Test func manifestValidation() throws {
    let root = try scratchDirectory()
    defer { try? FileManager.default.removeItem(at: root) }
    let folder = root.appendingPathComponent("sample")
    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    let file = folder.appendingPathComponent("mod.json")
    let good = """
    {"id":"sample","name":"Sample","api":1,"place":"right","size":220}
    """
    try good.write(to: file, atomically: true, encoding: .utf8)
    let manifest = try ModManifest.load(from: folder)
    #expect(manifest.id == "sample")
    #expect(manifest.name == "Sample")
    #expect(manifest.api == 1)
    #expect(manifest.place == .right)
    #expect(manifest.size == 220)

    try good.replacingOccurrences(of: "220", with: "800").write(to: file, atomically: true, encoding: .utf8)
    #expect(try ModManifest.load(from: folder).size == 800)

    for bad in [
      "{}", good.replacingOccurrences(of: "220", with: "0"),
      good.replacingOccurrences(of: "220", with: "800.1"),
      good.replacingOccurrences(of: "right", with: "left"),
      good.replacingOccurrences(of: "sample", with: "other"),
      good.replacingOccurrences(of: ":1", with: ":2")
    ] {
      try bad.write(to: file, atomically: true, encoding: .utf8)
      #expect(throws: (any Error).self) { try ModManifest.load(from: folder) }
    }
  }

  @Test func overlayOnlyManifestLoadsKeyBindings() throws {
    let entries = """
    {"id":"open-2","key":"shift+cmd+P","title":"Open Palette"},
    {"id":"close","key":"cmd+ctrl+alt+escape","title":"Close Palette"}
    """
    let manifest = try decodeManifest(entries)
    #expect(manifest.place == ModManifest.Placement.none)
    #expect(manifest.size == nil)
    #expect(manifest.keys.map(\.id) == ["open-2", "close"])
    #expect(manifest.keys.map(\.key.spelling) == ["cmd+shift+p", "cmd+alt+ctrl+escape"])
  }

  @Test(arguments: ["shift+p", "cmd+enter", "cmd+cmd+p", "cmd+f13", "cmd++p", "cmd+é", "meta+cmd+f1"])
  func invalidKeyBinding(_ shortcut: String) {
    #expect(throws: (any Error).self) {
      try decodeManifest(#"{"id":"open","key":"\#(shortcut)","title":"Open"}"#)
    }
  }

  @Test func keyBindingsHaveUniqueIDsAndABoundedCount() throws {
    let entries = (1 ... 9).map { #"{"id":"key-\#($0)","key":"cmd+f\#($0)","title":"Open"}"# }
    #expect(try decodeManifest(entries.prefix(8).joined(separator: ",")).keys.count == 8)
    #expect(throws: (any Error).self) { try decodeManifest(entries.joined(separator: ",")) }
    #expect(throws: (any Error).self) {
      try decodeManifest(entries[0] + #",{"id":"key-1","key":"cmd+f2","title":"Other"}"#)
    }
  }

  private func decodeManifest(_ keys: String) throws -> ModManifest {
    let data = Data(#"{"id":"sample","name":"Sample","api":1,"place":"none","keys":[\#(keys)]}"#.utf8)
    return try JSONDecoder().decode(ModManifest.self, from: data)
  }

  @Test func watchesCreationInPlaceWritesAndAtomicSaves() async throws {
    let root = try scratchDirectory()
    defer { try? FileManager.default.removeItem(at: root) }
    let directory = root.appendingPathComponent("mods")
    let loader = ModLoader(directory: directory)
    var snapshots = loader.snapshots.makeAsyncIterator()
    await loader.reload()
    let absent = await snapshots.next()
    #expect(absent?.scripts.isEmpty == true)
    #expect(absent?.installedIDs?.isEmpty == true)
    let folder = directory.appendingPathComponent("watched")
    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    let manifest = """
    {"id":"watched","name":"Watched","api":1,"place":"bottom","size":80}
    """
    let manifestURL = folder.appendingPathComponent("mod.json")
    try manifest.write(to: manifestURL, atomically: true, encoding: .utf8)
    let source = folder.appendingPathComponent("main.js")
    try "first".write(to: source, atomically: true, encoding: .utf8)
    #expect(await snapshots.next()?.scripts.first?.source == "first")

    try "second".write(to: source, atomically: false, encoding: .utf8)
    #expect(await snapshots.next()?.scripts.first?.source == "second")

    try "third".write(to: source, atomically: true, encoding: .utf8)
    #expect(await snapshots.next()?.scripts.first?.source == "third")

    try manifest.replacingOccurrences(of: "Watched", with: "Renamed")
      .write(to: manifestURL, atomically: true, encoding: .utf8)
    #expect(await snapshots.next()?.scripts.first?.manifest.name == "Renamed")

    try FileManager.default.removeItem(at: source)
    let missing = await snapshots.next()
    #expect(missing?.scripts.isEmpty == true)
    #expect(missing?.issues.first?.id == "watched")
    #expect(missing?.installedIDs == ["watched"])

    try FileManager.default.removeItem(at: folder)
    await loader.reload()
    #expect(await snapshots.next()?.installedIDs?.isEmpty == true)
    await loader.close()
    #expect(await snapshots.next() == nil)
  }

  @Test func bundledExamplesRender() async throws {
    let directory = repositoryRoot.appendingPathComponent("docs/mods/examples")
    let loader = ModLoader(directory: directory)
    await loader.reload()
    await loader.close()
    let result = await collect(loader.snapshots)
    let snapshot = try #require(result.first)
    #expect(snapshot.issues.isEmpty)
    #expect(snapshot.scripts.map(\.manifest.id) == [
      "agents", "clock", "gh-issues", "git-diff", "last-command", "palette", "search", "tabs"
    ])
    for script in snapshot.scripts {
      let runtime = ModRuntime(modID: script.manifest.id, state: testState(), timeLimit: .seconds(10))
      var presentations = runtime.presentations.makeAsyncIterator()
      await runtime.start(source: script.source)
      if script.manifest.id == "palette" {
        await runtime.deliver(.key(id: "open"))
        #expect(await presentations.next()?.overlay != nil)
      }
      await runtime.close()
      #expect(await collect(runtime.nodes).count == (script.manifest.place == .none ? 0 : 1), "\(script.manifest.id)")
      #expect(await collect(runtime.effects).isEmpty, "\(script.manifest.id)")
    }
  }

  private var repositoryRoot: URL {
    URL(fileURLWithPath: #filePath)
      .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
  }

  private func scratchDirectory() throws -> URL {
    let directory = repositoryRoot.appendingPathComponent(".build/mod-loader-\(UUID())")
    try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    return directory
  }
}
