import Darwin
import Foundation
@testable import Mods
import Testing

@Suite(.timeLimit(.minutes(1)))
struct ModProcessRunnerTests {
  @Test func resolvesInjectedPathAndPassesArgumentsLiterally() async throws {
    let fixture = try ModExecFixture()
    defer { fixture.remove() }
    let bin = fixture.root.appendingPathComponent("bin")
    try FileManager.default.createDirectory(at: bin, withIntermediateDirectories: true)
    try fixture.executable("bin/rg", body: """
    printf '%s\\0' "$@"
    printf '%s\\n%s' "$PWD" "$MOD_TEST_VALUE" >&2
    if read -r ignored; then exit 99; fi
    exit 7
    """)
    let runner = ModProcessRunner(
      environment: ["PATH": "/nonexistent:\(bin.path):/usr/bin:/bin", "MOD_TEST_VALUE": "環境"],
      home: fixture.root.path
    )
    let arguments = ["two words", "", "$(exit 99); *", "日本語\n行"]
    let result = try await runner.run(ModExecRequest(program: "rg", arguments: arguments))
    #expect(result == ModExecResult(
      code: 7, stdout: arguments.map { $0 + "\0" }.joined(),
      stderr: fixture.root.path + "\n環境", timedOut: false, truncated: false
    ))
    do {
      _ = try await runner.run(ModExecRequest(program: "missing-mod-cli", arguments: []))
      Issue.record("Expected missing program to fail.")
    } catch {
      #expect(error.localizedDescription == "missing-mod-cli not found in PATH.")
    }
  }

  @Test func ignoresEmptyAndRelativePathEntriesAndFiltersChildPath() async throws {
    let fixture = try ModExecFixture()
    defer { fixture.remove() }
    let bin = fixture.root.appendingPathComponent("trusted-bin")
    let relative = fixture.root.appendingPathComponent("relbin")
    try FileManager.default.createDirectory(at: bin, withIntermediateDirectories: true)
    try FileManager.default.createDirectory(at: relative, withIntermediateDirectories: true)
    try fixture.executable("rg", body: "exit 77")
    try fixture.executable("relbin/rg", body: "exit 78")
    try fixture.executable("gh", body: "exit 79")
    try fixture.executable("trusted-bin/rg", body: "printf '%s' \"$PATH\"")
    let runner = ModProcessRunner(
      environment: ["PATH": ":relbin::.:\(bin.path):~/bin:"], home: fixture.root.path
    )
    let result = try await runner.run(ModExecRequest(program: "rg", arguments: []))
    #expect(result.code == 0)
    #expect(result.stdout == bin.path)
    do {
      _ = try await runner.run(ModExecRequest(program: "gh", arguments: []))
      Issue.record("An empty PATH entry must not resolve the working directory.")
    } catch {
      #expect(error.localizedDescription == "gh not found in PATH.")
    }
  }

  @Test func shutdownWaitsForEveryProcessGroupAndRejectsNewLaunches() async throws {
    let fixture = try ModExecFixture()
    defer { fixture.remove() }
    try fixture.installSleepingGroup()
    let runner = fixture.runner
    let otherPIDs = fixture.root.appendingPathComponent("other-pids")
    let first = Task { try await runner.run(ModExecRequest(program: "rg", arguments: [fixture.pids.path])) }
    let second = Task { try await runner.run(ModExecRequest(program: "rg", arguments: [otherPIDs.path])) }
    defer {
      first.cancel()
      second.cancel()
    }
    let running = try await fixture.runningPIDs() + fixture.runningPIDs(from: otherPIDs)
    await runner.shutdown()
    await #expect(throws: CancellationError.self) { try await first.value }
    await #expect(throws: CancellationError.self) { try await second.value }
    #expect(await fixture.didStop(running))
    await #expect(throws: CancellationError.self) {
      try await runner.run(ModExecRequest(program: "rg", arguments: [fixture.pids.path]))
    }
  }

  @Test func rapidlyExitingProcessesDeliverBothStreams() async throws {
    let fixture = try ModExecFixture()
    defer { fixture.remove() }
    try fixture.executable("rg", body: """
    printf '%s' "$1"
    printf '%s' "$1" >&2
    """)
    let runner = fixture.runner
    try await withThrowingTaskGroup(of: ModExecResult.self) { group in
      for index in 0 ..< 24 {
        group.addTask {
          try await runner.run(ModExecRequest(program: "rg", arguments: [String(index)]))
        }
      }
      var results: Set<String> = []
      for try await result in group {
        #expect(result.code == 0)
        #expect(result.stdout == result.stderr)
        results.insert(result.stdout)
      }
      #expect(results == Set((0 ..< 24).map { String($0) }))
    }
  }

  @Test func capsBothPipesAndReplacesInvalidUTF8() async throws {
    let fixture = try ModExecFixture()
    defer { fixture.remove() }
    try fixture.executable("rg", body: """
    printf '\\377'
    /bin/dd if=/dev/zero bs=65536 count=18 2>/dev/null &
    /bin/dd if=/dev/zero bs=65536 count=18 >&2 2>/dev/null &
    wait
    """)
    let result = try await fixture.runner.run(ModExecRequest(program: "rg", arguments: []))
    #expect(result.code == 0)
    #expect(!result.timedOut)
    #expect(result.truncated)
    #expect(result.stdout.first == "\u{FFFD}")
    #expect(result.stdout.utf8.count == ModLimits.execOutputBytes + 2)
    #expect(result.stderr.utf8.count == ModLimits.execOutputBytes)
  }

  @Test func injectedDeadlineTerminatesTheGroup() async throws {
    let fixture = try ModExecFixture()
    defer { fixture.remove() }
    try fixture.installSleepingGroup()
    let (timeouts, trigger) = AsyncStream<Void>.makeStream(bufferingPolicy: .bufferingNewest(1))
    let timeout: ModProcessCapture.Timeout = { duration in
      #expect(duration == .seconds(20))
      var timer = timeouts.makeAsyncIterator()
      await timer.next()
    }
    let runner = ModProcessRunner(environment: fixture.environment, home: fixture.root.path, waitForTimeout: timeout)
    let task = Task {
      try await runner.run(ModExecRequest(program: "rg", arguments: [fixture.pids.path], timeout: .seconds(20)))
    }
    defer { task.cancel() }
    let running = try await fixture.runningPIDs()
    #expect(running.allSatisfy(ModExecFixture.isRunning))
    trigger.yield(())
    let result = try await task.value
    #expect(result.timedOut)
    #expect(result.code == 128 + SIGKILL)
    #expect(await fixture.didStop(running))
  }

  @Test(arguments: [false, true])
  func runtimeCloseOrStopTerminatesTheGroup(stopWithTimeouts: Bool) async throws {
    let fixture = try ModExecFixture()
    defer { fixture.remove() }
    try fixture.installSleepingGroup()
    let clock = TestJavaScriptClock()
    let policy = ModExec(programs: ["rg"], isApproved: { true }, run: { [runner = fixture.runner] request in
      try await runner.run(request)
    })
    let runtime = ModRuntime(
      modID: "stop", state: testState(), timeLimit: .seconds(10), exec: policy,
      didFreeVM: nil, javascriptNow: clock.now
    )
    var effects = runtime.effects.makeAsyncIterator()
    try await runtime.start(source: """
    st.exec("rg", [\(jsString(fixture.pids.path))], { timeout: 60000 });
    st.render(state => {
      if (state.tabs[0].title.startsWith("Loop")) {
        st.toast("entered");
        while (true) {}
      }
      return st.text("ready");
    });
    """)
    let running = try await fixture.runningPIDs()
    #expect(running.allSatisfy(ModExecFixture.isRunning))
    if stopWithTimeouts {
      for index in 0 ..< 3 {
        let change = Task { await runtime.updateState(testState(title: "Loop \(index)")) }
        #expect(await effects.next() == .toast("entered"))
        clock.advance()
        await change.value
        if case let .error(message) = await effects.next() {
          #expect(message.contains(index == 2 ? "Mod stopped" : "timed out"))
        } else {
          Issue.record("Expected a JavaScript timeout.")
        }
      }
      #expect(await fixture.didStop(running))
    }
    await runtime.close()
    #expect(await fixture.didStop(running))
  }
}

struct ModExecFixture {
  let root: URL

  init() throws {
    let repository = URL(fileURLWithPath: #filePath)
      .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
    root = repository.appendingPathComponent(".build/mod-exec-test-\(UUID())")
    try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
  }

  var environment: [String: String] {
    [
      "PATH": root.path + ":/usr/bin:/bin",
      "HOME": root.path,
      "GIT_CONFIG_NOSYSTEM": "1",
      "GIT_CONFIG_GLOBAL": "/dev/null"
    ]
  }

  var runner: ModProcessRunner {
    ModProcessRunner(environment: environment, home: root.path)
  }

  var pids: URL {
    root.appendingPathComponent("pids")
  }

  func executable(_ name: String, body: String) throws {
    let file = root.appendingPathComponent(name)
    try ("#!/bin/sh\n" + body + "\n").write(to: file, atomically: true, encoding: .utf8)
    try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: file.path)
  }

  func installSleepingGroup() throws {
    try executable("rg", body: """
    trap '' TERM
    (trap '' TERM; exec /bin/sleep 120) &
    printf '%s %s\\n' "$$" "$!" > "$1"
    wait
    """)
  }

  func runningPIDs(from file: URL? = nil) async throws -> [pid_t] {
    let deadline = ContinuousClock.now + .seconds(10)
    while ContinuousClock.now < deadline {
      if let contents = try? String(contentsOf: file ?? pids, encoding: .utf8), contents.hasSuffix("\n") {
        let ids = contents.split(whereSeparator: \.isWhitespace).compactMap { pid_t($0) }
        if ids.count == 2, ids.allSatisfy({ $0 > 0 }) { return ids }
      }
      try await Task.sleep(for: .milliseconds(10))
    }
    throw ModFailure("Test process group did not report its PIDs.")
  }

  func didStop(_ pids: [pid_t]) async -> Bool {
    let deadline = ContinuousClock.now + .seconds(10)
    while pids.contains(where: Self.isRunning), ContinuousClock.now < deadline {
      try? await Task.sleep(for: .milliseconds(10))
    }
    return !pids.contains(where: Self.isRunning)
  }

  static func isRunning(_ pid: pid_t) -> Bool {
    kill(pid, 0) == 0
  }

  func remove() {
    try? FileManager.default.removeItem(at: root)
  }
}

func jsString(_ string: String) throws -> String {
  try #require(String(data: JSONEncoder().encode(string), encoding: .utf8))
}
