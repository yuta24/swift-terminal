import Darwin
import Dispatch
import Foundation

public actor ModLoader {
  public struct Script: Equatable, Sendable {
    public let manifest: ModManifest
    public let source: String
  }

  public struct Issue: Equatable, Identifiable, Sendable {
    public let id: String
    public let message: String
  }

  public struct Snapshot: Equatable, Sendable {
    public let revision = UUID()
    public let scripts: [Script]
    public let issues: [Issue]
    /// Nil when the directory could not be enumerated.
    public let installedIDs: Set<String>?

    public init(scripts: [Script] = [], issues: [Issue] = [], installedIDs: Set<String>? = nil) {
      self.scripts = scripts
      self.issues = issues
      self.installedIDs = installedIDs
    }
  }

  nonisolated public let snapshots: AsyncStream<Snapshot>
  private let output: AsyncStream<Snapshot>.Continuation
  private let directory: URL
  private let watchQueue = DispatchQueue(label: "swift-terminal.mods.files")
  private var watchers: [DispatchSourceFileSystemObject] = []
  private var changeTask: Task<Void, Never>?
  private var closed = false

  public init(directory: URL) {
    self.directory = directory.standardizedFileURL
    (snapshots, output) = AsyncStream.makeStream(bufferingPolicy: .bufferingNewest(1))
  }

  isolated deinit {
    close()
  }

  /// Rescan the directory and recreate watches for both in-place writes and atomic replacements.
  public func reload() {
    guard !closed else { return }
    changeTask?.cancel()
    changeTask = nil
    let previous = watchers
    watchers.removeAll()
    output.yield(scan())
    for watcher in previous {
      watcher.cancel()
    }
  }

  public func close() {
    closed = true
    changeTask?.cancel()
    changeTask = nil
    for watcher in watchers {
      watcher.cancel()
    }
    watchers.removeAll()
    output.finish()
  }

  private func scan() -> Snapshot {
    watch(directory)
    let candidates: [URL]
    do {
      candidates = try FileManager.default.contentsOfDirectory(
        at: directory, includingPropertiesForKeys: [.isDirectoryKey], options: .skipsHiddenFiles
      ).sorted { $0.lastPathComponent < $1.lastPathComponent }
    } catch let error as CocoaError where error.code == .fileReadNoSuchFile || error.code == .fileNoSuchFile {
      watchNearestAncestor()
      return Snapshot(installedIDs: [])
    } catch {
      return Snapshot(issues: [Issue(id: "Mods directory", message: error.localizedDescription)])
    }

    var scripts: [Script] = []
    var issues: [Issue] = []
    var installedIDs: Set<String> = []
    for candidate in candidates {
      let id = candidate.lastPathComponent
      do {
        let folder = candidate.resolvingSymlinksInPath()
        guard try folder.resourceValues(forKeys: [.isDirectoryKey]).isDirectory == true else { continue }
        installedIDs.insert(id)
        try scripts.append(load(candidate))
      } catch {
        // Keep the record for an installed mod with a temporary file or permission error.
        installedIDs.insert(id)
        issues.append(Issue(id: id, message: error.localizedDescription))
      }
    }
    return Snapshot(scripts: scripts, issues: issues, installedIDs: installedIDs)
  }

  private func load(_ candidate: URL) throws -> Script {
    watch(candidate)
    let manifestURL = candidate.appendingPathComponent("mod.json")
    let scriptURL = candidate.appendingPathComponent("main.js")
    watch(manifestURL)
    watch(scriptURL)
    try requireFile(manifestURL)
    let manifest = try ModManifest.load(from: candidate)
    try requireFile(scriptURL)
    return try Script(manifest: manifest, source: String(contentsOf: scriptURL, encoding: .utf8))
  }

  private func requireFile(_ url: URL) throws {
    let file = url.resolvingSymlinksInPath()
    guard try file.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile == true else {
      throw ModFailure("\(url.lastPathComponent) must be a regular file.")
    }
  }

  private func watchNearestAncestor() {
    var parent = directory.deletingLastPathComponent()
    while !FileManager.default.fileExists(atPath: parent.path) {
      let next = parent.deletingLastPathComponent()
      guard next != parent else { return }
      parent = next
    }
    watch(parent)
  }

  private func watch(_ url: URL) {
    let descriptor = open(url.path, O_EVTONLY)
    guard descriptor >= 0 else { return }
    let source = DispatchSource.makeFileSystemObjectSource(
      fileDescriptor: descriptor,
      eventMask: [.write, .extend, .attrib, .rename, .delete, .revoke],
      queue: watchQueue
    )
    source.setEventHandler { [weak self] in
      Task { await self?.scheduleReload() }
    }
    source.setCancelHandler { _ = Darwin.close(descriptor) }
    source.activate()
    watchers.append(source)
  }

  private func scheduleReload() {
    guard !closed else { return }
    changeTask?.cancel()
    changeTask = Task { [weak self] in
      do { try await Task.sleep(for: .milliseconds(300)) } catch { return }
      await self?.reload()
    }
  }
}
