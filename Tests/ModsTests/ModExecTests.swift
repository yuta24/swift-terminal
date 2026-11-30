import Foundation
@testable import Mods
import Synchronization
import Testing

@Suite(.timeLimit(.minutes(1)))
struct ModExecTests {
  @Test func refusesUnapprovedAndUndeclaredPrograms() async {
    let policy = ModExec(programs: ["git"], isApproved: { false }, run: { _ in
      Issue.record("An unapproved command reached the runner.")
      throw CancellationError()
    })
    let runtime = ModRuntime(modID: "approval", state: testState(), timeLimit: .seconds(5), exec: policy)
    await runtime.start(source: """
    for (const name of ["git", "rg", "/usr/bin/git"]) {
      try { st.exec(name, []); } catch (error) { st.toast(error.message); }
    }
    st.render(() => st.text("still visible"));
    """)
    await runtime.close()
    #expect(await collect(runtime.effects) == [
      .toast("Exec is not approved. Open Settings → Mods."),
      .toast("Exec program is not declared in mod.json."),
      .toast("Exec program is not declared in mod.json.")
    ])
    #expect(await collect(runtime.nodes) == [.text("still visible", style: .body, color: .primary)])
  }

  @Test func execManifestRejectsPathsDuplicatesAndTooManyNames() throws {
    let invalid = [
      ["/usr/bin/git"], ["nested/git"], [".."], ["git", "git"],
      (0 ..< 9).map { "tool-\($0)" }
    ]
    for declaration in invalid {
      #expect(throws: ModFailure.self) { try manifest(declaration) }
    }
    #expect(try manifest(["git", "gh", "rg"]).exec == ["git", "gh", "rg"])
  }

  @Test func resolvesResultsAndRendersPromiseContinuations() async throws {
    let policy = ModExec(programs: ["rg", "missing"], isApproved: { true }, run: { request in
      if request.program == "missing" { throw ModFailure("missing not found in PATH.") }
      #expect(request.arguments == ["a b", "--literal"])
      #expect(request.cwd == "/example")
      #expect(request.timeout == .seconds(60))
      return ModExecResult(code: 7, stdout: "out\0日本語", stderr: "err", timedOut: false, truncated: true)
    })
    let runtime = ModRuntime(modID: "promise", state: testState(), timeLimit: .seconds(5), exec: policy)
    var effects = runtime.effects.makeAsyncIterator()
    await runtime.start(source: """
    let result;
    st.render(() => st.text(result?.stdout || "waiting"));
    (async () => {
      result = await st.exec("rg", ["a b", "--literal"], { cwd: "/example", timeout: 80000 });
      st.toast(JSON.stringify(result));
      try { await st.exec("missing", []); }
      catch (e) { st.toast(e instanceof Error ? e.message : "Expected an Error"); }
    })();
    """)
    guard case let .toast(json) = await effects.next() else {
      await runtime.close()
      Issue.record("Expected the exec result.")
      return
    }
    let output = try #require(JSONSerialization.jsonObject(with: Data(json.utf8)) as? [String: Any])
    #expect(output["code"] as? Int == 7)
    #expect(output["stdout"] as? String == "out\0日本語")
    #expect(output["stderr"] as? String == "err")
    #expect(output["timedOut"] as? Bool == false)
    #expect(output["truncated"] as? Bool == true)
    #expect(await effects.next() == .toast("missing not found in PATH."))
    await runtime.close()
    #expect(await collect(runtime.nodes) == [.text("out\0日本語", style: .body, color: .primary)])
  }

  @Test func limitsConcurrentWorkEvenWhenArgumentsRunJavaScript() async {
    let policy = ModExec(programs: ["rg"], isApproved: { true }, run: { _ in
      try await Task.sleep(for: .seconds(90))
      throw CancellationError()
    })
    let runtime = ModRuntime(modID: "concurrency", state: testState(), timeLimit: .seconds(5), exec: policy)
    await runtime.start(source: """
    const args = [];
    Object.defineProperty(args, "0", { get() {
      for (let i = 0; i < 4; i++) st.exec("rg", []);
      return "fifth";
    } });
    try { st.exec("rg", args); }
    catch (e) { st.toast(e.message); }
    """)
    await runtime.close()
    #expect(await collect(runtime.effects) == [.toast("Too many concurrent exec calls.")])
  }

  @Test func promiseContinuationUsesTheJavaScriptTimeLimit() async {
    let policy = ModExec(programs: ["rg"], isApproved: { true }, run: { _ in
      ModExecResult(code: 0, stdout: "", stderr: "", timedOut: false, truncated: false)
    })
    let clock = TestJavaScriptClock()
    let runtime = ModRuntime(
      modID: "promise-timeout", state: testState(), timeLimit: .seconds(10),
      exec: policy, didFreeVM: nil, javascriptNow: clock.now
    )
    var effects = runtime.effects.makeAsyncIterator()
    await runtime.start(source: """
    st.exec("rg", []).then(() => {
      st.toast("continued");
      while (true) {}
    });
    """)
    #expect(await effects.next() == .toast("continued"))
    clock.advance()
    #expect(await effects.next() == .error("JavaScript timed out."))
    await runtime.close()
  }

  private func manifest(_ declarations: [String]) throws -> ModManifest {
    let object: [String: Any] = ["id": "fixture", "name": "Fixture", "api": 1, "place": "none", "exec": declarations]
    return try JSONDecoder().decode(ModManifest.self, from: JSONSerialization.data(withJSONObject: object))
  }
}

final class TestJavaScriptClock: Sendable {
  private let offset = Mutex(Duration.zero)

  func now() -> ContinuousClock.Instant {
    ContinuousClock.now + offset.withLock { $0 }
  }

  func advance() {
    offset.withLock { $0 += .seconds(11) }
  }
}
