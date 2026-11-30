import Mods
import Testing

@Suite(.timeLimit(.minutes(1)))
struct ModInputErrorTests {
  enum Input: CaseIterable {
    case load, event, click, timer

    var afterRenderRegistration: String {
      switch self {
      case .load:
        "st.on('state', () => {}); fail();"
      case .event:
        """
        st.on("commandFinished", fail);
        st.on("commandFinished", () => {});
        """
      case .click:
        ""
      case .timer:
        "setTimeout(fail, 1);"
      }
    }
  }

  @Test(arguments: Input.allCases)
  func inputErrorSurvivesItsRenderAndClearsOnRecovery(_ input: Input) async throws {
    let runtime = ModRuntime(modID: "error-presentation", state: testState(), timeLimit: .seconds(10))
    var presentations = runtime.presentations.makeAsyncIterator()
    var effects = runtime.effects.makeAsyncIterator()
    await runtime.start(source: """
    let label = "before";
    function fail() {
      label = "after";
      throw Error("input failed");
    }
    st.render(state => st.button(label + ": " + state.tabs[0].title, fail));
    \(input.afterRenderRegistration)
    """)
    switch input {
    case .load:
      break
    case .event:
      await runtime.deliver(.commandFinished(paneId: "p", exitCode: 1, durationMs: 1))
    case .click:
      guard case let .button(_, id, _) = await presentations.next()?.node else {
        Issue.record("Expected a clickable panel.")
        await runtime.close()
        return
      }
      await runtime.click(id)
    case .timer:
      #expect(await effects.next() == .error("Error: input failed"))
      // A no-op actor call waits for the timer turn to complete after the error is emitted.
      await runtime.updateState(testState())
    }
    let failed = try #require(await presentations.next())
    #expect(buttonLabel(failed) == "after: First")
    #expect(failed.error == "Error: input failed")

    await runtime.updateState(testState(title: "Recovered"))
    let recovered = try #require(await presentations.next())
    #expect(buttonLabel(recovered) == "after: Recovered")
    #expect(recovered.error == nil)
    await runtime.close()
  }

  private func buttonLabel(_ presentation: ModRuntime.Presentation) -> String? {
    guard case let .button(label, _, _) = presentation.node else { return nil }
    return label
  }
}
