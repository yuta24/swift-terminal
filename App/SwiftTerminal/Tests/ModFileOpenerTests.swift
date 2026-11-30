import Foundation
import Testing

@Suite(.timeLimit(.minutes(1)))
struct ModFileOpenerTests {
  @Test func textUsesThePlainTextHandlerAndFallsBackToFinderForTerminals() throws {
    let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
      .deletingLastPathComponent().deletingLastPathComponent().appendingPathComponent(".build/mod-opener-\(UUID())")
    try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: root) }
    let file = root.appendingPathComponent("script.js")
    let editor = try bundle("Editor", id: "test.editor", in: root)
    let terminal = try bundle("Terminal", id: "com.apple.Terminal", in: root)
    let ghostty = try bundle("Ghostty", id: "com.mitchellh.ghostty", in: root)
    let profileHandler = try bundle(
      "Profile Handler",
      id: "test.handler",
      types: ["com.apple.terminal.session"],
      in: root
    )

    #expect(ModFileOpener.action(for: .text(file), textEditor: { editor }) == .edit(file, application: editor))
    for unavailable in [terminal, ghostty, profileHandler, nil] {
      #expect(ModFileOpener.action(for: .text(file), textEditor: { unavailable }) == .reveal(file))
    }
    #expect(ModFileOpener.action(for: .document(file), textEditor: { nil }) == .open(file))
    #expect(ModFileOpener.action(for: .reveal(file), textEditor: { editor }) == .reveal(file))
  }

  private func bundle(_ name: String, id: String, types: [String] = [], in root: URL) throws -> URL {
    let url = root.appendingPathComponent("\(name).app", isDirectory: true)
    let contents = url.appendingPathComponent("Contents", isDirectory: true)
    try FileManager.default.createDirectory(at: contents, withIntermediateDirectories: true)
    let info: [String: Any] = [
      "CFBundleIdentifier": id,
      "CFBundleName": name,
      "CFBundlePackageType": "APPL",
      "CFBundleDocumentTypes": [["LSItemContentTypes": types]]
    ]
    try PropertyListSerialization.data(fromPropertyList: info, format: .xml, options: 0)
      .write(to: contents.appendingPathComponent("Info.plist"))
    return url
  }
}
