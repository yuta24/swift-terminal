import Foundation
import Mods
import Terminal
import TerminalSession

extension WindowModel {
  private typealias ModAction = (WindowModel, [String: String]) -> Void

  private static let modCommands: [ModCommand: ModAction] = [
    .newTab: { model, _ in model.addSession() },
    .selectTab: { model, args in
      if let id = model.modTabID(args) { model.selectSession(id) }
    },
    .closeTab: { model, args in
      if let id = model.modTabID(args) { model.closeSession(id) }
    },
    .selectPane: { model, args in
      if let id = args["paneId"].flatMap(UUID.init(uuidString:)) { model.selectPane(id) }
    },
    .splitPane: { model, args in
      guard let tab = model.selectedSessionID, let direction = args["direction"] else { return }
      let directions = ["right": GHOSTTY_SPLIT_DIRECTION_RIGHT, "down": GHOSTTY_SPLIT_DIRECTION_DOWN]
      if let split = directions[direction] { model.splitLeaf(model.focusedLeaf(for: tab), direction: split) }
    },
    .focusPane: { model, args in
      guard let tab = model.selectedSessionID, let direction = args["direction"] else { return }
      let directions = [
        "left": GHOSTTY_GOTO_SPLIT_LEFT, "right": GHOSTTY_GOTO_SPLIT_RIGHT,
        "up": GHOSTTY_GOTO_SPLIT_UP, "down": GHOSTTY_GOTO_SPLIT_DOWN
      ]
      if let move = directions[direction] { model.gotoSplit(from: model.focusedLeaf(for: tab), direction: move) }
    }
  ]

  func runModCommand(_ command: ModCommand, args: [String: String] = [:]) {
    Self.modCommands[command]?(self, args)
  }

  private func modTabID(_ args: [String: String]) -> UUID? {
    guard let uuid = args["tabId"].flatMap(UUID.init(uuidString:)),
          sessions.contains(where: { $0.id == uuid }) else { return nil }
    return uuid
  }

  var modWorkingDirectory: String? {
    guard let tab = selectedSessionID else { return nil }
    let cwd = leafWorkingDirectories[focusedLeaf(for: tab)]
    return cwd?.hasPrefix("/") == true ? cwd : nil
  }

  var modState: ModState {
    ModState(
      windowId: id.uuidString,
      selectedTabId: selectedSessionID?.uuidString,
      tabs: sessions.map { session in
        let focused = focusedLeaf(for: session.id)
        let panes = splitTrees[session.id]?.allLeafIDs ?? [session.id]
        return ModState.Tab(
          id: session.id.uuidString,
          title: session.title,
          selected: selectedSessionID == session.id,
          panes: panes.map { id in
            ModState.Pane(id: id.uuidString, cwd: leafWorkingDirectories[id], focused: id == focused,
                          status: modProgramStatus(for: id))
          }
        )
      }
    )
  }

  private func modProgramStatus(for paneID: UUID) -> ModState.ProgramStatus? {
    guard let status = leafProgramStatuses[paneID] else { return nil }
    let root = status.root.map(Self.modStatusRecord)
    let children = status.children.map(Self.modStatusRecord)
    guard root != nil || !children.isEmpty else { return nil }
    return ModState.ProgramStatus(root: root, records: children)
  }

  private static func modStatusRecord(_ record: ProgramStatusRecords.Record) -> ModState.ProgramStatus.Record {
    ModState.ProgramStatus.Record(id: record.id, state: record.state.rawValue, kind: record.kind?.rawValue,
                                  progress: record.progress, app: record.app, title: record.title,
                                  message: record.message)
  }
}
