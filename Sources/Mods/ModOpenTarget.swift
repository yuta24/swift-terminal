import Darwin
import Foundation
import UniformTypeIdentifiers

public enum ModOpenTarget: Equatable, Sendable {
  case web(URL)
  case text(URL)
  case document(URL)
  case reveal(URL)

  public var url: URL {
    switch self {
    case let .web(url), let .text(url), let .document(url), let .reveal(url): url
    }
  }

  public static func resolve(_ target: String) throws -> Self {
    guard !target.utf8.contains(0) else { throw ModFailure("Invalid open target.") }
    if target.hasPrefix("/") {
      return try existingFile(URL(fileURLWithPath: target))
    }
    if let url = URL(string: target), let scheme = url.scheme?.lowercased() {
      switch scheme {
      case "http", "https":
        if let host = url.host, !host.isEmpty { return .web(url) }
      case "file":
        let host = url.host?.lowercased() ?? ""
        if url.path.hasPrefix("/"), host.isEmpty || host == "localhost" {
          return try existingFile(URL(fileURLWithPath: url.path))
        }
      default:
        break
      }
    }
    throw ModFailure("open requires an http or https URL or an absolute file path.")
  }

  /// These formats go to Finder even if an installed app registers one as text or source.
  private static let finderFormats: Set<String> = [
    "terminal", "term", "pkg", "dmg", "mobileconfig", "shortcut", "tcl", "html", "htm", "xhtml"
  ]

  private static let genericTypes: Set<UTType> = [.item, .content, .data]

  private static func existingFile(_ url: URL) throws -> Self {
    guard !url.path.utf8.contains(0) else { throw ModFailure("Invalid file path.") }
    let file = url.resolvingSymlinksInPath()
    guard FileManager.default.fileExists(atPath: file.path) else { throw ModFailure("File does not exist.") }
    let facts = try file.resourceValues(forKeys: [.isRegularFileKey, .contentTypeKey, .isAliasFileKey, .isPackageKey])
    let ext = file.pathExtension.lowercased()
    let type = facts.contentType
    if facts.isPackage == true || type?.conforms(to: .package) == true { return .reveal(file) }
    guard facts.isRegularFile == true else { throw ModFailure("open requires a file or package.") }
    if facts.isAliasFile == true || finderFormats.contains(ext) || type?.conforms(to: .html) == true
      || access(file.path, X_OK) == 0 {
      return .reveal(file)
    }
    if type?.conforms(to: .image) == true || type?.conforms(to: .pdf) == true {
      return .document(file)
    }
    if type?.conforms(to: .plainText) == true || type?.conforms(to: .sourceCode) == true {
      return .text(file)
    }
    if ext.isEmpty || type == nil || type?.isDynamic == true, ModTextFile.hasTextPrefix(file) {
      return .text(file)
    }
    return .reveal(file)
  }
}
