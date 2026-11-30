public enum ModEffect: Equatable, Sendable {
  case run(ModCommand, [String: String])
  case toast(String)
  case open(ModOpenTarget)
  case error(String)
}

public enum ModCommand: String, Sendable {
  case newTab = "tab.new"
  case selectTab = "tab.select"
  case closeTab = "tab.close"
  case splitPane = "pane.split"
  case focusPane = "pane.focus"
  case selectPane = "pane.select"

  var argumentName: String? {
    switch self {
    case .newTab: nil
    case .selectTab, .closeTab: "tabId"
    case .selectPane: "paneId"
    case .splitPane, .focusPane: "direction"
    }
  }

  func accepts(_ argument: String) -> Bool {
    switch self {
    case .splitPane: ["right", "down"].contains(argument)
    case .focusPane: ["left", "right", "up", "down"].contains(argument)
    case .selectTab, .closeTab: !argument.isEmpty
    case .newTab, .selectPane: true
    }
  }
}
