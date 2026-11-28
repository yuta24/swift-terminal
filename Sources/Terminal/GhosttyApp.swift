import AppKit
import TerminalSession

/// Compatibility facade for application settings. libghostty-vt has no app singleton.
@MainActor public final class GhosttyApp {
  public static let shared = GhosttyApp()
  static let configChanged = Notification.Name("TerminalConfigurationChanged")
  var fontFamily = ""
  var fontSize: CGFloat = 13
  var command: String?
  var colors: [String: String] = [:]
  /// `clipboard-read` / `clipboard-write`: allow, ask or deny (Ghostty's defaults: ask, allow).
  var clipboard = ClipboardSettings()

  private init() {}

  /// The user's `~/.config/ghostty/config`, then `path` (the app's own settings, which name the
  /// appearance theme with `theme = ...`).
  public func reloadConfig(from path: String) {
    let user = FileManager.default.homeDirectoryForCurrentUser
      .appendingPathComponent(".config/ghostty/config").path
    load(files: [user, path])
    NotificationCenter.default.post(name: Self.configChanged, object: nil)
  }

  /// Where `theme = name` is looked up: the user's themes, then the bundled ones.
  static var themeDirectories: [URL] {
    let user = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(".config/ghostty/themes")
    let bundled = Bundle.module.resourceURL?.appendingPathComponent("ghostty-resources/ghostty/themes")
    return [user, bundled].compactMap(\.self)
  }

  /// Resets the settings and reads `files` in order.
  func load(files: [String], themeDirectories: [URL] = GhosttyApp.themeDirectories) {
    fontFamily = ""
    fontSize = 13
    command = nil
    colors = [:]
    clipboard = ClipboardSettings()
    for file in files {
      guard let contents = try? String(contentsOfFile: file, encoding: .utf8) else { continue }
      parse(contents, themeDirectories: themeDirectories)
    }
  }

  /// Keys a theme file may set: colors only. As in Ghostty, a theme never changes the other
  /// settings (the clipboard policy, the command, fonts), wherever the theme is named.
  static let themeKeys: Set<String> = ["foreground", "background", "cursor-color", "palette"]

  /// `themeDirectories` nil: `contents` is a theme file, read for its colors only.
  func parse(_ contents: String, themeDirectories: [URL]?) {
    for line in contents.components(separatedBy: .newlines) {
      if line.trimmingCharacters(in: .whitespaces).hasPrefix("#") { continue }
      let pair = line.split(separator: "=", maxSplits: 1, omittingEmptySubsequences: false)
      guard pair.count == 2 else { continue }
      let key = pair[0].trimmingCharacters(in: .whitespaces)
      let value = pair[1].trimmingCharacters(in: .whitespaces)
      if themeDirectories == nil, !Self.themeKeys.contains(key) { continue }
      switch key {
      case "font-family": fontFamily = value
      case "font-size": if let size = Double(value), size.isFinite, size > 0 { fontSize = min(96, max(6, size)) }
      case "command": command = value.isEmpty ? nil : value
      case "foreground", "background", "cursor-color": colors[key] = value
      // An unknown value keeps the current one.
      case "clipboard-read": if let policy = ClipboardPolicy(rawValue: value) { clipboard.read = policy }
      case "clipboard-write": if let policy = ClipboardPolicy(rawValue: value) { clipboard.write = policy }
      case "palette":
        let entry = value.split(separator: "=", maxSplits: 1)
        if entry.count == 2, let index = Int(entry[0].trimmingCharacters(in: .whitespaces)),
           (0 ..< 256).contains(index) {
          colors["palette:\(index)"] = entry[1].trimmingCharacters(in: .whitespaces)
        }
      case "theme":
        // Theme files use the same simple color syntax. Do not recurse into theme references
        // (a theme's own `theme` key is skipped above).
        for directory in themeDirectories ?? [] {
          if let theme = try? String(contentsOf: directory.appendingPathComponent(value), encoding: .utf8) {
            parse(theme, themeDirectories: nil)
            break
          }
        }
      default: break
      }
    }
  }
}
