import Foundation
import TerminalSession
import Testing

struct ModProgramStatusTests {
  @Test func focusDismissesFinishedReportsAndPreservesOngoingReports() throws {
    let model = WindowModel()
    let first = try #require(model.selectedSessionID)
    model.addSession()
    let second = try #require(model.selectedSessionID)
    var reports = ProgramStatusRecords()
    reports.report(.init(state: .done, app: "build", title: "Build"))
    reports.report(.init(id: "z", state: .error, message: "Failed"))
    reports.report(.init(id: "a", state: .blocked, kind: .question, progress: 40, message: "Continue?"))
    model.updateProgramStatus(reports, for: first)
    let status = try #require(model.modState.tabs.first?.panes.first?.status)
    #expect(status.root?.state == "done")
    #expect(status.records.map(\.id) == ["a", "z"])
    #expect(status.records.first?.kind == "question")
    #expect(status.records.first?.progress == 40)
    #expect(model.modState.tabs.last?.panes.first?.status == nil)

    model.selectSession(first)
    let focused = try #require(model.modState.tabs.first?.panes.first?.status)
    #expect(focused.root == nil)
    #expect(focused.records.map(\.id) == ["a"])
    #expect(focused.records.first?.app == "build")

    reports.report(.init(id: "a", state: .working, progress: 42))
    model.updateProgramStatus(reports, for: first)
    let next = try #require(model.modState.tabs.first?.panes.first?.status)
    #expect(next.root == nil)
    #expect(next.records.map(\.id) == ["a"])
    #expect(next.records.first?.progress == 42)

    reports.report(.init(id: "z", state: .error, message: "Failed"))
    model.updateProgramStatus(reports, for: first)
    #expect(model.modState.tabs.first?.panes.first?.status?.records.map(\.id) == ["a", "z"])
    model.selectSession(second)
    model.closeSession(first)
    model.updateProgramStatus(reports, for: first)
    #expect(model.leafProgramStatuses[first] == nil)
  }

  @Test func paneSelectChoosesTheCorrectTabAndSplit() throws {
    let model = WindowModel()
    let first = try #require(model.selectedSessionID)
    model.runModCommand(.splitPane, args: ["direction": "right"])
    let split = model.focusedLeaf(for: first)
    let otherWindow = WindowModel()
    let otherPane = try #require(otherWindow.selectedSessionID)
    model.addSession()
    let second = try #require(model.selectedSessionID)
    var restored: ModHost.Pane?
    model.modHost.restoreTerminalFocus = { restored = $0 }

    model.runModCommand(.selectPane, args: ["paneId": otherPane.uuidString])
    #expect(model.selectedSessionID == second)
    #expect(restored == nil)
    model.runModCommand(.selectPane, args: ["paneId": first.uuidString])
    #expect(model.selectedSessionID == first)
    #expect(model.focusedLeaf(for: first) == first)
    model.runModCommand(.selectPane, args: ["paneId": split.uuidString])
    #expect(model.focusedLeaf(for: first) == split)
    #expect(restored == .init(tab: first, leaf: split))
    restored = nil
    model.runModCommand(.selectPane, args: ["paneId": split.uuidString])
    #expect(restored == .init(tab: first, leaf: split))

    model.closeSplitLeaf(first)
    model.selectSession(second)
    model.runModCommand(.selectPane, args: ["paneId": first.uuidString])
    #expect(model.selectedSessionID == second)
  }
}
