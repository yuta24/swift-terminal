import Foundation
import Terminal
import TerminalSession

struct SidebarTab {
  struct Pane: Identifiable {
    let id: UUID
    let title: String
    let isFocused: Bool
    let status: ProgramStatusRecords.Record?
  }

  let status: ProgramStatusRecords.Record?
  /// A single-pane tab has no disclosure button.
  let isExpanded: Bool?
  let panes: [Pane]

  static func paneStatus(_ records: ProgramStatusRecords) -> ProgramStatusRecords.Record? {
    highestPriority((records.root.map { [$0] } ?? []) + records.children)
  }

  static func tabStatus(_ records: [ProgramStatusRecords.Record]) -> ProgramStatusRecords.Record? {
    highestPriority(records.filter { $0.state != .idle })
  }

  private static func highestPriority(_ records: [ProgramStatusRecords.Record]) -> ProgramStatusRecords.Record? {
    records.max { priority($0.state) < priority($1.state) }
  }

  private static func priority(_ state: ProgramStatusRecords.Record.State) -> Int {
    switch state {
    case .blocked: 4
    case .error: 3
    case .working: 2
    case .done: 1
    case .idle: 0
    }
  }
}

extension WindowModel {
  func sidebarTab(for sessionID: UUID) -> SidebarTab {
    let leaves = splitTrees[sessionID]?.allLeafIDs ?? [sessionID]
    let statuses = leafProgramStatuses
    let paneStatuses = leaves.map { statuses[$0].flatMap(SidebarTab.paneStatus) }
    let isExpanded = leaves.count >= 2 ? !sidebarCollapsedSessionIDs.contains(sessionID) : nil
    let focused = selectedSessionID == sessionID ? focusedLeaf(for: sessionID) : nil
    let panes = isExpanded == true ? zip(leaves, paneStatuses).map { leaf, status in
      SidebarTab.Pane(id: leaf, title: sidebarPaneTitle(for: leaf), isFocused: leaf == focused, status: status)
    } : []
    return SidebarTab(
      status: SidebarTab.tabStatus(paneStatuses.compactMap(\.self)),
      isExpanded: isExpanded,
      panes: panes
    )
  }

  private func sidebarPaneTitle(for leafID: UUID) -> String {
    if let title = leafTitles[leafID] { return title }
    if let pwd = leafWorkingDirectories[leafID], !pwd.isEmpty {
      return (pwd as NSString).lastPathComponent
    }
    return "Pane"
  }
}
