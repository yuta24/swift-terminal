import Foundation

public struct ModState: Equatable, Sendable {
  public struct Pane: Equatable, Sendable {
    public let id: String
    public let cwd: String?
    public let focused: Bool
    public let status: ProgramStatus?

    public init(id: String, cwd: String?, focused: Bool, status: ProgramStatus? = nil) {
      self.id = id
      self.cwd = cwd
      self.focused = focused
      self.status = status
    }

    var json: [String: Any] {
      ["id": id, "cwd": cwd as Any? ?? NSNull(), "focused": focused, "status": status?.json as Any? ?? NSNull()]
    }
  }

  public struct Tab: Equatable, Sendable {
    public let id: String
    public let title: String
    public let selected: Bool
    public let panes: [Pane]

    public init(id: String, title: String, selected: Bool, panes: [Pane]) {
      self.id = id
      self.title = title
      self.selected = selected
      self.panes = panes
    }

    var json: [String: Any] {
      ["id": id, "title": title, "selected": selected, "panes": panes.map(\.json)]
    }
  }

  public let windowId: String
  public let selectedTabId: String?
  public let tabs: [Tab]

  public init(windowId: String, selectedTabId: String?, tabs: [Tab]) {
    self.windowId = windowId
    self.selectedTabId = selectedTabId
    self.tabs = tabs
  }

  var json: [String: Any] {
    ["windowId": windowId, "selectedTabId": selectedTabId as Any? ?? NSNull(), "tabs": tabs.map(\.json)]
  }
}

public enum ModEvent: Equatable, Sendable {
  case state(ModState)
  case commandFinished(paneId: String, exitCode: Int16, durationMs: Double)

  case key(id: String)
  case overlayClosed

  var kind: Kind {
    switch self {
    case .state: .state
    case .commandFinished: .commandFinished
    case .key: .key
    case .overlayClosed: .overlayClosed
    }
  }

  var json: [String: Any] {
    switch self {
    case let .state(state):
      state.json
    case let .commandFinished(paneId, exitCode, durationMs):
      ["paneId": paneId, "exitCode": exitCode, "durationMs": durationMs]
    case let .key(id): ["id": id]
    case .overlayClosed: [:]
    }
  }

  enum Kind: String {
    case state
    case commandFinished
    case key
    case overlayClosed
  }
}
