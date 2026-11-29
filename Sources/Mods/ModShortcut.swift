public struct ModShortcut: Hashable, Sendable {
  public enum Modifier: String, CaseIterable, Hashable, Sendable {
    case command = "cmd"
    case shift
    case option = "alt"
    case control = "ctrl"
  }

  public let key: String
  public let modifiers: Set<Modifier>

  init?(_ spelling: String) {
    let parts = spelling.split(separator: "+", omittingEmptySubsequences: false)
    guard let key = parts.last.map(String.init),
          Self.namedKeys.contains(key) || (key.utf8.count == 1 && key.utf8.allSatisfy(Self.isAlphanumeric)) else {
      return nil
    }
    let names = parts.dropLast()
    let modifiers = Set(names.compactMap { Modifier(rawValue: String($0)) })
    guard modifiers.count == names.count, modifiers.contains(.command) else { return nil }
    self.key = key.lowercased()
    self.modifiers = modifiers
  }

  public var spelling: String {
    (Modifier.allCases.filter { modifiers.contains($0) }.map(\.rawValue) + [key]).joined(separator: "+")
  }

  static func isAlphanumeric(_ byte: UInt8) -> Bool {
    (48 ... 57).contains(byte) || (65 ... 90).contains(byte) || (97 ... 122).contains(byte)
  }

  private static let namedKeys = Set(
    ["space", "return", "escape", "up", "down", "left", "right"] + (1 ... 12).map { "f\($0)" }
  )
}
