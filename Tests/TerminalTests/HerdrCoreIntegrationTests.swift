import Darwin
import Foundation
@testable import TerminalSession
import Testing

struct HerdrCoreIntegrationTests {
  /// Start only our own foreground core. No hc subcommand that discovers or autostarts
  /// a server is used, even for cleanup. All client RPCs explicitly name the private socket.
  @Test(.enabled(if: ProcessInfo.processInfo.environment["HC_INTEGRATION"] == "1"))
  func persistentShell() async throws {
    let work = URL(filePath: FileManager.default.currentDirectoryPath)
    let name = "h" + UUID().uuidString.prefix(6)
    let scratch = work.appending(path: ".build/\(name)")
    let path = work.appending(path: "\(name).sock").path
    let env = ProcessInfo.processInfo.environment
    let binary = env["HC_BINARY"] ?? (env["PATH"] ?? "").split(separator: ":").map { "\($0)/hc" }
      .first(where: FileManager.default.isExecutableFile(atPath:))
    let core = Process()
    core.executableURL = try URL(filePath: #require(binary))
    core.arguments = ["serve"]
    core.currentDirectoryURL = scratch
    for dir in ["home", "tmp", "state", "config", "runtime"] {
      try FileManager.default.createDirectory(at: scratch.appending(path: dir), withIntermediateDirectories: true)
    }
    defer { try? FileManager.default.removeItem(at: scratch) }
    core.environment = [
      "HOME": scratch.appending(path: "home").path, "TMPDIR": scratch.appending(path: "tmp").path,
      "HC_SESSION": "swift-terminal-\(name)", "HC_SOCKET": path, "HC_LAUNCHD_DIRECT": String(getpid()),
      "XDG_STATE_HOME": scratch.appending(path: "state").path,
      "XDG_CONFIG_HOME": scratch.appending(path: "config").path,
      "XDG_RUNTIME_DIR": scratch.appending(path: "runtime").path, "PATH": "/usr/bin:/bin:/usr/sbin:/sbin",
      "SHELL": "/bin/sh", "LANG": "en_US.UTF-8"
    ]
    try core.run()
    let client = HerdrCoreClient.shared(path: path)
    do {
      try #require(await eventually { FileManager.default.fileExists(atPath: path) })
      try await exercise(path: path)
      try await overflow(path: path, client: client)
    } catch {
      try await shutdown(core, client: client)
      throw error
    }
    try await shutdown(core, client: client)
    #expect(!FileManager.default.fileExists(atPath: path))
  }

  private func exercise(path: String) async throws {
    let terminal = try await HerdrCoreBrowser.run(path: path)
    #expect(try await HerdrCoreBrowser.list(path: path).contains { $0.terminal == terminal.terminal })
    let pane = HerdrCoreSession(reference: terminal)
    defer { pane.close() }
    let events = HCEvents()
    try pane.start(receive: events.record)
    try #require(await eventually { events.state.withLock { $0.frame != nil } })
    pane.resize(columns: 51, rows: 13, cellWidth: 8, cellHeight: 16)
    pane.send(Data("printf 'PERSIST-%s\\n' OK; stty size\r".utf8))
    try #require(await eventually { events.shows("PERSIST-OK") && events.shows("13 51") })
    pane.close()
    let restored = HerdrCoreSession(reference: terminal, restoring: true)
    defer { restored.close() }
    let next = HCEvents()
    try restored.start(receive: next.record)
    try #require(await eventually { next.shows("PERSIST-OK") })
    restored.send(Data("printf 'RESTORED-%s\\n' OK\r".utf8))
    try #require(await eventually { next.shows("RESTORED-OK") })
  }

  private func overflow(path: String, client: HerdrCoreClient) async throws {
    // The mode change is deliberately after the credit window and before the 4 MiB cutoff.
    // It disappears with the backlog. The replacement paint must clear mouse tracking.
    let script = #"""
    stty -echo
    printf '\033[?1000hREADY\n'
    read go
    awk 'BEGIN { for(i=0;i<8192;i++) printf "%062d\n",i }'
    printf '\033[?1000l'
    awk 'BEGIN { for(i=0;i<81920;i++) printf "%062d\n",i }'
    printf '\033[H\033[2JAFTER-FLOOD'
    read done
    """#
    let record = try await client.call(
      "terminal.run",
      ["argv": .array([.string("/bin/sh"), .string("-c"), .string(script)])]
    )
    let address = try #require(record["address"]?.string)
    let ref = HerdrCoreReference(socketPath: path, terminal: address, label: address)
    let pane = HerdrCoreSession(reference: ref)
    defer { pane.close() }
    let events = HCEvents()
    try pane.start(receive: events.record)
    try #require(await eventually { events.shows("READY") && events.state.withLock { $0.frame?.mouseReporting == true }
    })
    let gate = MockGate()
    defer { gate.open() }
    pane.send(Data("go\r".utf8))
    pane.enqueue { _ in gate.wait() }
    try #require(await eventually {
      let result = try? await client.call("terminal.read", ["terminal": .string(address), "lines": .int(0)])
      return result?["text"]?.string?.contains("AFTER-FLOOD") == true
    })
    #expect(!events.shows("AFTER-FLOOD"))
    gate.open()
    try #require(await eventually { events.shows("AFTER-FLOOD") })
    let visible = events.state.withLock { $0.frame?.plainText.trimmingCharacters(in: .whitespacesAndNewlines) }
    #expect(visible == "AFTER-FLOOD")
    #expect(events.state.withLock { $0.frame?.mouseReporting == false })
  }

  private func shutdown(_ core: Process, client: HerdrCoreClient) async throws {
    guard core.isRunning else { throw HCError.invalid("Test core exited with \(core.terminationStatus)") }
    do {
      let result = try await client.call("terminal.list", ["all": .bool(true)])
      for item in try #require(result["terminals"]?.array) {
        let target = try ["terminal": JSONValue.string(#require(item["address"]?.string))]
        if item["state"]?.string == "live" {
          _ = try await client.call("terminal.kill", target)
          try #require(await eventually {
            let record = try? await client.call("terminal.get", target)
            return record?["state"]?.string == "finished"
          })
        }
        _ = try await client.call("terminal.rm", target)
      }
      let final = try await client.call("terminal.list", ["all": .bool(true)])
      #expect(final["terminals"]?.array?.isEmpty == true)
      _ = try await client.call("server.stop")
      try #require(await eventually { !core.isRunning })
      #expect(core.terminationStatus == 0)
    } catch {
      _ = try? await client.call("server.stop")
      if await !(eventually(timeout: .seconds(2)) { !core.isRunning }) { core.terminate() }
      throw error
    }
  }
}
