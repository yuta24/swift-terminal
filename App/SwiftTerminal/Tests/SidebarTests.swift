import Foundation
import Observation
import Synchronization
import Terminal
import TerminalSession
import Testing

struct SidebarTests {
  @Test func tabStatusUsesTheHighestPriorityAndKeepsItsDetails() {
    let idle = ProgramStatusRecords.Record(state: .idle)
    let done = ProgramStatusRecords.Record(state: .done)
    let working = ProgramStatusRecords.Record(state: .working, progress: 42)
    let error = ProgramStatusRecords.Record(state: .error, title: "Build")
    let blocked = ProgramStatusRecords.Record(state: .blocked, kind: .auth, app: "builder", message: "Sign in")
    #expect(SidebarTab.tabStatus([]) == nil)
    #expect(SidebarTab.tabStatus([idle]) == nil)
    #expect(SidebarTab.tabStatus([idle, done]) == done)
    #expect(SidebarTab.tabStatus([done, working, idle]) == working)
    #expect(SidebarTab.tabStatus([error, idle, working, done]) == error)
    #expect(SidebarTab.tabStatus([error, idle, working, done, blocked]) == blocked)
  }

  @Test func paneStatusUsesTheHighestPriorityChildWhenThereIsNoRoot() {
    var records = ProgramStatusRecords()
    #expect(SidebarTab.paneStatus(records) == nil)
    let blocked = ProgramStatusRecords.Record(id: "build/wait", state: .blocked, kind: .question, message: "Continue?")
    records.report(.init(id: "build", state: .working, app: "builder"))
    records.report(blocked)
    records.report(.init(id: "test", state: .error))
    let pane = SidebarTab.paneStatus(records)
    #expect(pane?.id == blocked.id)
    #expect(pane?.kind == blocked.kind)
    #expect(pane?.message == blocked.message)
    #expect(pane?.app == "builder")
  }

  @Test(arguments: [ProgramStatusRecords.Record.State.working, .idle])
  func blockedChildSuppliesThePaneAndTabStatus(_ rootState: ProgramStatusRecords.Record.State) throws {
    let model = WindowModel()
    let tab = try #require(model.selectedSessionID)
    model.runModCommand(.splitPane, args: ["direction": "right"])
    var records = ProgramStatusRecords()
    let root = ProgramStatusRecords.Record(state: rootState, app: "root", title: "Parent", message: "Root message")
    let blocked = ProgramStatusRecords.Record(id: "child", state: .blocked, kind: .permission,
                                              app: "child", title: "Approve changes", message: "Proceed?")
    records.report(root)
    records.report(blocked)
    model.updateProgramStatus(records, for: tab)
    let sidebar = model.sidebarTab(for: tab)
    #expect(sidebar.panes.first?.status == blocked)
    #expect(sidebar.status == blocked)

    let blockedRoot = ProgramStatusRecords.Record(state: .blocked, kind: .auth)
    records.report(blockedRoot)
    #expect(SidebarTab.paneStatus(records) == blockedRoot)
  }

  @Test func focusingEachPaneDismissesFinishedBadgesFromTheSidebar() throws {
    let model = WindowModel()
    let tab = try #require(model.selectedSessionID)
    model.runModCommand(.splitPane, args: ["direction": "right"])
    let split = model.focusedLeaf(for: tab)
    try #require(split != tab)
    model.addSession()

    var first = ProgramStatusRecords()
    first.report(.init(state: .error, message: "Failed"))
    model.updateProgramStatus(first, for: tab)
    var second = ProgramStatusRecords()
    second.report(.init(id: "build", state: .done, message: "Finished"))
    model.updateProgramStatus(second, for: split)
    #expect(model.sidebarTab(for: tab).status?.state == .error)

    model.selectPane(tab)
    let sidebar = model.sidebarTab(for: tab)
    #expect(sidebar.panes.first?.status == nil)
    #expect(sidebar.status?.state == .done)

    model.selectPane(split)
    #expect(model.sidebarTab(for: tab).panes.last?.status == nil)
    #expect(model.sidebarTab(for: tab).status == nil)
  }

  @Test func paneRowsFollowTheSplitAndSelectThePaneWithTheExistingFocusAction() throws {
    let model = WindowModel()
    let tab = try #require(model.selectedSessionID)
    #expect(model.sidebarTab(for: tab).isExpanded == nil)
    #expect(model.sidebarTab(for: tab).panes.isEmpty)

    model.runModCommand(.splitPane, args: ["direction": "right"])
    let split = model.focusedLeaf(for: tab)
    try #require(split != tab)
    model.updatePwd("/workspace/terminal/", for: tab)
    model.updatePwd("/workspace/testing", for: split)
    model.updateTitle("Tests", for: split)
    let sidebar = model.sidebarTab(for: tab)
    #expect(sidebar.isExpanded == true)
    #expect(sidebar.panes.map(\.id) == [tab, split])
    #expect(sidebar.panes.map(\.title) == ["terminal", "Tests"])
    #expect(sidebar.panes.filter(\.isFocused).map(\.id) == [split])

    model.updateTitle("", for: split)
    #expect(model.sidebarTab(for: tab).panes.last?.title == "testing")
    model.addSession()
    #expect(model.sidebarTab(for: tab).panes.map(\.isFocused) == [false, false])
    var restored: ModHost.Pane?
    model.modHost.restoreTerminalFocus = { restored = $0 }
    let row = try #require(sidebar.panes.first)
    model.selectPane(row.id)
    #expect(model.selectedSessionID == tab)
    #expect(model.focusedLeaf(for: tab) == row.id)
    #expect(restored == .init(tab: tab, leaf: row.id))
    #expect(model.sidebarTab(for: tab).panes.first?.isFocused == true)

    model.closeSplitLeaf(split)
    #expect(model.sidebarTab(for: tab).isExpanded == nil)
    #expect(model.sidebarTab(for: tab).panes.isEmpty)
  }

  @Test func recordsPaneTitlesWithoutChangingTheExistingTabTitleRules() throws {
    let model = WindowModel()
    let tab = try #require(model.selectedSessionID)
    model.updateTitle("Original", for: tab)
    model.runModCommand(.splitPane, args: ["direction": "right"])
    let split = model.focusedLeaf(for: tab)
    try #require(split != tab)
    model.updateTitle("Focused split", for: split)
    #expect(model.activeTitle == "Focused split")

    model.selectPane(tab)
    #expect(model.activeTitle == "Focused split")
    model.updateTitle("Background split", for: split)
    #expect(model.activeTitle == "Focused split")
    #expect(model.leafTitles == [tab: "Original", split: "Background split"])

    model.selectPane(split)
    model.updateTitle("Original leaf update", for: tab)
    #expect(model.activeTitle == "Original leaf update")
    #expect(model.leafTitles[split] == "Background split")
    model.closeSplitLeaf(split)
    model.updateTitle("Late title", for: split)
    #expect(model.leafTitles[split] == nil)
  }

  @Test func rexRowsUseTheServersLayoutOrder() throws {
    let model = WindowModel()
    let view = try RexSessionView(json: JSONValue.parse(Data("""
    {"active_window_id":"window:test","windows":[
      {"window_id":"window:test","focused_block_id":"block:a","layers":[
        {"kind":"tiled","layout":{"split":{
          "direction":"horizontal","before":{"block_id":"block:z"},"after":{"block_id":"block:a"}
        }}}
      ]}
    ]}
    """.utf8)))
    let layout = try #require(RexWindowLayout.make(from: view))
    let tab = model.addRemoteSession(.init(sessionID: "session:test", label: "Test"), layout: layout).id
    let rows = model.sidebarTab(for: tab).panes
    #expect(rows.map(\.id) == ["block:z", "block:a"].map(RexLeafID.leaf(forBlock:)))
    #expect(rows.map(\.isFocused) == [false, true])
  }

  @Test func sidebarStatusChangesLeaveTerminalModelInputsUnchanged() throws {
    let model = WindowModel()
    let tab = try #require(model.selectedSessionID)
    let sidebarChanged = Mutex(false)
    let terminalChanged = Mutex(false)
    withObservationTracking {
      _ = model.sidebarTab(for: tab)
    } onChange: {
      sidebarChanged.withLock { $0 = true }
    }
    withObservationTracking {
      _ = (model.sessions, model.selectedSessionID, model.splitTrees, model.focusedLeafIDs)
      _ = (model.leafWorkingDirectories, model.remoteZoomedLeaves, model.hoverUrl, model.structuralVersion)
    } onChange: {
      terminalChanged.withLock { $0 = true }
    }
    var records = ProgramStatusRecords()
    records.report(.init(state: .working))
    model.updateProgramStatus(records, for: tab)
    #expect(sidebarChanged.withLock { $0 })
    #expect(!terminalChanged.withLock { $0 })
  }
}

extension SidebarTests {
  @Test func collapseIsPerTabAndRoundTripsWithAnOptionalSnapshotField() throws {
    let model = WindowModel()
    let first = try #require(model.selectedSessionID)
    model.runModCommand(.splitPane, args: ["direction": "right"])
    model.addSession()
    let second = try #require(model.selectedSessionID)
    model.runModCommand(.splitPane, args: ["direction": "right"])
    var status = ProgramStatusRecords()
    status.report(.init(id: "work", state: .working, progress: 15))
    model.updateProgramStatus(status, for: first)
    model.toggleSidebarPanes(for: first)
    #expect(model.sidebarTab(for: first).isExpanded == false)
    #expect(model.sidebarTab(for: first).panes.isEmpty)
    #expect(model.sidebarTab(for: first).status?.progress == 15)
    #expect(model.sidebarTab(for: second).isExpanded == true)

    let encoder = JSONEncoder()
    let decoder = JSONDecoder()
    let savedData = try encoder.encode(AppSnapshot(windows: [model.snapshot()]))
    let saved = try #require(decoder.decode(AppSnapshot.self, from: savedData).windows.first)
    let restored = WindowModel(restoring: saved)
    #expect(restored.sidebarTab(for: first).isExpanded == false)
    #expect(restored.sidebarTab(for: second).isExpanded == true)
    restored.toggleSidebarPanes(for: first)
    #expect(restored.sidebarTab(for: first).panes.count == 2)

    let reopened = try encoder.encode(AppSnapshot(windows: [restored.snapshot()]))
    let reopenedJSON = try #require(String(bytes: reopened, encoding: .utf8))
    #expect(!reopenedJSON.contains("sidebarCollapsedSessionIDs"))

    model.closeSession(first)
    #expect(model.sidebarCollapsedSessionIDs.isEmpty)
  }

  @Test func legacySnapshotWithoutSidebarFieldOpensThePaneTree() throws {
    let legacyJSON = """
    {
      "version": 1,
      "windows": [
        {
          "id": "00000000-0000-0000-0000-000000000001",
          "sessions": [{"id": "00000000-0000-0000-0000-000000000002", "title": "Terminal 1"}],
          "selectedSessionID": "00000000-0000-0000-0000-000000000002",
          "splitTrees": [
            "00000000-0000-0000-0000-000000000002",
            {
              "type": "split",
              "split": {
                "direction": {"horizontal": {}},
                "ratio": 0.5,
                "left": {"type": "leaf", "id": "00000000-0000-0000-0000-000000000002"},
                "right": {"type": "leaf", "id": "00000000-0000-0000-0000-000000000003"}
              }
            }
          ],
          "focusedLeafIDs": ["00000000-0000-0000-0000-000000000002", "00000000-0000-0000-0000-000000000003"],
          "sessionNumber": 1
        }
      ]
    }
    """
    let snapshot = try JSONDecoder().decode(AppSnapshot.self, from: Data(legacyJSON.utf8))
    let window = try #require(snapshot.windows.first)
    #expect(window.sidebarCollapsedSessionIDs == nil)
    let model = WindowModel(restoring: window)
    let tab = try #require(model.selectedSessionID)
    #expect(model.sidebarTab(for: tab).isExpanded == true)
    #expect(model.sidebarTab(for: tab).panes.count == 2)
  }

  @Test func transferCarriesThePaneTitleAndCollapseStateToAnotherWindow() throws {
    let coordinator = AppCoordinator()
    let source = coordinator.createWindow()
    let destination = coordinator.createWindow()
    let tab = try #require(source.selectedSessionID)
    let destinationTab = try #require(destination.selectedSessionID)
    source.updateTitle("Main shell", for: tab)
    source.runModCommand(.splitPane, args: ["direction": "right"])
    let split = source.focusedLeaf(for: tab)
    try #require(split != tab)
    source.updateTitle("Split shell", for: split)
    source.toggleSidebarPanes(for: tab)

    coordinator.transferSession(tab, from: source.id, to: destination.id, at: 1)
    #expect(source.leafTitles.isEmpty)
    #expect(source.sidebarCollapsedSessionIDs.isEmpty)
    #expect(destination.sessions.map(\.id) == [destinationTab, tab])
    #expect(destination.leafTitles == [tab: "Main shell"])
    #expect(destination.activeTitle == "Split shell")
    #expect(destination.sidebarCollapsedSessionIDs == [tab])

    destination.runModCommand(.splitPane, args: ["direction": "right"])
    #expect(destination.sidebarTab(for: tab).isExpanded == false)
    destination.toggleSidebarPanes(for: tab)
    #expect(destination.sidebarTab(for: tab).panes.first?.title == "Main shell")
  }

  @Test func droppingOnAnyPaneInsertsTheTabImmediatelyAfterItsParent() throws {
    let model = WindowModel()
    let parent = try #require(model.selectedSessionID)
    model.runModCommand(.splitPane, args: ["direction": "right"])
    model.addSession()
    let following = try #require(model.selectedSessionID)
    model.addSession()
    let dragged = try #require(model.selectedSessionID)
    let rows = model.sidebarTab(for: parent).panes
    try #require(rows.count == 2)
    let positions = rows.map {
      SidebarView.DropTarget.pane(tab: parent, leaf: $0.id).insertionIndex(in: model.sessions)
    }
    #expect(positions == [1, 1])
    try model.moveSession(dragged, toIndex: #require(positions.first))
    #expect(model.sessions.map(\.id) == [parent, dragged, following])
  }
}
