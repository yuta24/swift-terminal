import Mods
import Testing

@Suite(.serialized, .timeLimit(.minutes(1)))
struct ModStackTests {
  enum Input: CaseIterable {
    case recursion, parse, stringify, source

    var script: String {
      switch self {
      case .recursion:
        "function recurse(n) { return recurse(n + 1) + 1; } recurse(0);"
      case .parse:
        #"JSON.parse("[".repeat(200000) + "0" + "]".repeat(200000));"#
      case .stringify:
        """
        let node = {};
        for (let i = 0; i < 100000; i++) node = { node };
        JSON.stringify(node);
        """
      case .source:
        String(repeating: "(", count: 100_000) + "0" + String(repeating: ")", count: 100_000)
      }
    }
  }

  @Test(arguments: Input.allCases)
  func deepInputReportsRangeError(_ input: Input) async {
    let runtime = ModRuntime(modID: "stack", state: testState(), timeLimit: .seconds(10))
    await runtime.start(source: input.script)
    await runtime.close()
    #expect(await collect(runtime.effects) == [.error("RangeError: Maximum call stack size exceeded")])
  }

  @Test(arguments: [1, 4])
  func recursionDepthWithOptimizedCQuickJS(_ argumentCount: Int) async throws {
    let runtime = ModRuntime(modID: "stack-depth", state: testState(), timeLimit: .seconds(10))
    let parameters = argumentCount == 1 ? "depth" : "depth, a, b, c"
    let next = argumentCount == 1 ? "depth + 1" : "depth + 1, a, b, c"
    let initial = argumentCount == 1 ? "1" : "1, 2, 3, 4"
    await runtime.start(source: """
    let deepest = 0;
    function descend(\(parameters)) {
      deepest = depth;
      return descend(\(next)) + 1;
    }
    try { descend(\(initial)); }
    catch (error) {
      if (!(error instanceof RangeError)) throw error;
      st.toast(String(deepest));
    }
    """)
    await runtime.close()
    let effects = await collect(runtime.effects)
    guard effects.count == 1, case let .toast(depth) = effects.first else {
      Issue.record("Expected a catchable stack error and its depth. Effects: \(effects)")
      return
    }
    let reached = try #require(Int(depth))
    print("QuickJS recursion with \(argumentCount) argument(s): \(reached) frames")
    #expect(reached >= 200)
  }
}
