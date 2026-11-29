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

    public init(scripts: [Script] = [], issues: [Issue] = []) {
      self.scripts = scripts
      self.issues = issues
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
    let files = FileManager.default
    if !files.fileExists(atPath: directory.path) {
      watchNearestAncestor()
      return Snapshot()
    }

    watch(directory)
    var scripts: [Script] = []
    var issues: [Issue] = []
    do {
      let candidates = try files.contentsOfDirectory(
        at: directory, includingPropertiesForKeys: [.isDirectoryKey], options: .skipsHiddenFiles
      ).sorted { $0.lastPathComponent < $1.lastPathComponent }
      for candidate in candidates {
        do {
          let folder = candidate.resolvingSymlinksInPath()
          guard try folder.resourceValues(forKeys: [.isDirectoryKey]).isDirectory == true else { continue }
          try scripts.append(load(candidate))
        } catch {
          issues.append(Issue(id: candidate.lastPathComponent, message: error.localizedDescription))
        }
      }
    } catch {
      issues.append(Issue(id: "Mods directory", message: error.localizedDescription))
    }
    return Snapshot(scripts: scripts, issues: issues)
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
