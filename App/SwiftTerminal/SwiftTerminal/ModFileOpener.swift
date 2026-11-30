import AppKit
import Mods
import UniformTypeIdentifiers

enum ModFileOpener {
  enum Action: Equatable {
    case open(URL)
    case openInApplication(URL, application: URL)
    case reveal(URL)
  }

  static func perform(_ target: ModOpenTarget) {
    let workspace = NSWorkspace.shared
    // Resolve again before the handoff, since the file may have changed after JavaScript called open.
    guard let current = try? ModOpenTarget.resolve(target.url.absoluteString) else { return }
    switch action(
      for: current,
      textEditor: { workspace.urlForApplication(toOpen: UTType.plainText) },
      applicationForBundleIdentifier: workspace.urlForApplication(withBundleIdentifier:)
    ) {
    case let .open(url):
      workspace.open(url)
    case let .openInApplication(file, application):
      workspace.open([file], withApplicationAt: application, configuration: NSWorkspace.OpenConfiguration())
    case let .reveal(file):
      workspace.activateFileViewerSelecting([file])
    }
  }

  static func action(
    for target: ModOpenTarget,
    textEditor: () -> URL?,
    applicationForBundleIdentifier: (String) -> URL?
  ) -> Action {
    switch target {
    case let .web(url):
      .open(url)
    case let .document(file):
      if let application = applicationForBundleIdentifier("com.apple.Preview") {
        .openInApplication(file, application: application)
      } else {
        .reveal(file)
      }
    case let .reveal(file):
      .reveal(file)
    case let .text(file):
      if let application = textEditor()?.resolvingSymlinksInPath(), canEditText(in: application) {
        .openInApplication(file, application: application)
      } else {
        .reveal(file)
      }
    }
  }

  private static let terminalNames: Set<String> = [
    "alacritty", "contour", "ghostty", "hyper", "iterm", "iterm2", "kitty", "rex", "rio", "tabby", "warp", "wezterm"
  ]

  private static let terminalDocumentExtensions: Set<String> = ["terminal", "term", "command"]

  private static let terminalDocumentTypes: Set<String> = [
    "com.apple.terminal.settings", "com.apple.terminal.session", "com.apple.terminal.shell-script"
  ]

  private static func canEditText(in application: URL) -> Bool {
    guard let bundle = Bundle(url: application), let info = bundle.infoDictionary,
          info["CFBundlePackageType"] as? String == "APPL" else { return false }
    let identities = [
      application.deletingPathExtension().lastPathComponent,
      bundle.bundleIdentifier,
      info["CFBundleName"] as? String,
      info["CFBundleDisplayName"] as? String,
      info["CFBundleExecutable"] as? String
    ].compactMap(\.self)
    if identities.contains(where: isTerminalIdentity) { return false }
    let documentTypes = info["CFBundleDocumentTypes"] as? [[String: Any]] ?? []
    return !documentTypes.contains { entry in
      let types = entry["LSItemContentTypes"] as? [String] ?? []
      let extensions = entry["CFBundleTypeExtensions"] as? [String] ?? []
      return types.contains { terminalDocumentTypes.contains($0.lowercased()) }
        || extensions.contains { terminalDocumentExtensions.contains($0.lowercased()) }
    }
  }

  private static func isTerminalIdentity(_ identity: String) -> Bool {
    let name = identity.lowercased()
    if name.contains("terminal") { return true }
    return name.split(separator: ".").contains { terminalNames.contains(String($0)) }
  }
}
