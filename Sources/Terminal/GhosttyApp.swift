import AppKit

/// Compatibility facade for application settings. libghostty-vt has no app singleton.
@MainActor public final class GhosttyApp {
  public static let shared = GhosttyApp()
  static let configChanged = Notification.Name("TerminalConfigurationChanged")
  var fontFamily = ""
  var fontSize: CGFloat = 13
  var command: String?
  var colors: [String: String] = [:]

  private init() {}

  public func reloadConfig(from path: String) {
    fontFamily = ""
    fontSize = 13
    command = nil
    colors = [:]
    let user = FileManager.default.homeDirectoryForCurrentUser
      .appendingPathComponent(".config/ghostty/config").path
    for file in [user, path] {
      guard let contents = try? String(contentsOfFile: file, encoding: .utf8) else { continue }
      parse(contents, allowTheme: true)
    }
    NotificationCenter.default.post(name: Self.configChanged, object: nil)
  }

  private func parse(_ contents: String, allowTheme: Bool) {
    for line in contents.components(separatedBy: .newlines) {
      if line.trimmingCharacters(in: .whitespaces).hasPrefix("#") { continue }
      let pair = line.split(separator: "=", maxSplits: 1, omittingEmptySubsequences: false)
      guard pair.count == 2 else { continue }
      let key = pair[0].trimmingCharacters(in: .whitespaces)
      let value = pair[1].trimmingCharacters(in: .whitespaces)
      switch key {
      case "font-family": fontFamily = value
      case "font-size": if let size = Double(value), size.isFinite, size > 0 { fontSize = min(96, max(6, size)) }
      case "command": command = value.isEmpty ? nil : value
      case "foreground", "background", "cursor-color": colors[key] = value
      case "palette":
        let entry = value.split(separator: "=", maxSplits: 1)
        if entry.count == 2, let index = Int(entry[0].trimmingCharacters(in: .whitespaces)),
           (0 ..< 256).contains(index) {
          colors["palette:\(index)"] = entry[1].trimmingCharacters(in: .whitespaces)
        }
      case "theme" where allowTheme:
        // Theme files use the same simple color syntax. Do not recurse into theme references.
        let user = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(".config/ghostty/themes")
        let bundled = Bundle.module.resourceURL?.appendingPathComponent("ghostty-resources/ghostty/themes")
        for directory in [user, bundled].compactMap(\.self) {
          if let theme = try? String(contentsOf: directory.appendingPathComponent(value), encoding: .utf8) {
            parse(theme, allowTheme: false)
            break
          }
        }
      default: break
      }
    }
  }
}
