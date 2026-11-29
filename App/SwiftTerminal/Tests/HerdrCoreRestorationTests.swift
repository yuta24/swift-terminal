import AppKit
import Terminal
import TerminalSession
import Testing

struct HerdrCoreRestorationTests {
  @Test(arguments: [false, true])
  func missingRootClosesOnlyItsLeaf(splitWhileWaiting: Bool) throws {
    let tab = TerminalSession(title: "saved", herdrCore: HerdrCoreReference(
      socketPath: "/example.sock", terminal: "t1", label: "saved"
    ))
    let model = WindowModel()
    model.attachSession(tab)
    let container = TerminalContainerView()
    defer { container.teardownAll() }
    let binder = ModelBinder()
    let coordinator = AppCoordinator()
    let settings = AppSettings()
    binder.bind(container, model: model, settings: settings, appCoordinator: coordinator)
    container.update(sessions: model.sessions, selectedID: tab.id, splitTrees: [:], focusedLeafIDs: [:])
    let split = try #require(container.subviews.compactMap { $0 as? SplitContainerView }
      .first { $0.herdrRoot?.id == tab.id })
    let root = try #require(split.terminalView(for: tab.id))
    let missing = try #require(root.onMissingRestoredTerminal)
    if splitWhileWaiting { model.splitLeaf(tab.id, direction: GHOSTTY_SPLIT_DIRECTION_RIGHT) }
    container.update(sessions: model.sessions, selectedID: tab.id, splitTrees: model.splitTrees, focusedLeafIDs: [:])
    let local = model.splitTrees[tab.id]?.allLeafIDs.first { $0 != tab.id }
    let localView = local.flatMap { split.terminalView(for: $0) }
    missing()
    container.update(sessions: model.sessions, selectedID: model.selectedSessionID,
                     splitTrees: model.splitTrees, focusedLeafIDs: model.focusedLeafIDs)
    if splitWhileWaiting {
      let leaf = try #require(local)
      #expect(model.splitTrees[tab.id]?.allLeafIDs == [leaf])
      let remaining = try #require(model.sessions.first { $0.id == tab.id })
      #expect(remaining.herdrCore == nil)
      let original = try #require(localView)
      #expect(split.terminalView(for: leaf) === original)
      #expect(split.terminalView(for: tab.id) == nil)
    } else {
      #expect(!model.sessions.contains { $0.id == tab.id })
    }
  }

  @Test func restorationIsDecidedOnFirstUpdateOfEachBinding() throws {
    let binder = ModelBinder()
    let container = TerminalContainerView()
    defer { container.teardownAll() }
    let coordinator = AppCoordinator()
    let settings = AppSettings()
    func update(_ model: WindowModel) {
      binder.bind(container, model: model, settings: settings, appCoordinator: coordinator)
      container.update(
        sessions: model.sessions,
        selectedID: model.selectedSessionID,
        splitTrees: [:],
        focusedLeafIDs: [:]
      )
    }
    let fresh = WindowModel()
    update(fresh)
    let reference = HerdrCoreReference(socketPath: "/example.sock", terminal: "t1", label: "saved")
    for (model, restored) in [(fresh, false), (WindowModel(), true)] {
      let tab = TerminalSession(title: "shell", herdrCore: reference)
      model.attachSession(tab)
      update(model)
      let split = try #require(container.subviews.compactMap { $0 as? SplitContainerView }
        .first { $0.herdrRoot?.id == tab.id })
      let view = try #require(split.terminalView(for: tab.id))
      #expect((view.onMissingRestoredTerminal != nil) == restored)
    }
  }
}
