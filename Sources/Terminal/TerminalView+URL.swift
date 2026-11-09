import AppKit

private let allowedSchemes: Set<String> = ["http", "https", "mailto"]

extension TerminalView {
  func openUrl(_ urlString: String) {
    guard let url = URL(string: urlString),
          let scheme = url.scheme?.lowercased(),
          allowedSchemes.contains(scheme) else { return }
    NSWorkspace.shared.open(url)
  }
}
