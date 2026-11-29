import Foundation

public struct ModManifest: Decodable, Equatable, Sendable {
  public enum Placement: String, Decodable, Sendable {
    case right
    case bottom
  }

  public let id: String
  public let name: String
  public let api: Int
  public let place: Placement
  public let size: Double

  public static func load(from directory: URL) throws -> Self {
    let data = try Data(contentsOf: directory.appendingPathComponent("mod.json"))
    let manifest = try JSONDecoder().decode(Self.self, from: data)
    guard manifest.api == 1 else {
      throw ModFailure("Unsupported mod API \(manifest.api). Expected 1.")
    }
    guard manifest.id == directory.lastPathComponent,
          !manifest.name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
      throw ModFailure("mod.json requires an ID matching the directory and a nonempty name.")
    }
    guard manifest.size > 0, manifest.size <= Double(ModLimits.panelSize) else {
      throw ModFailure("Panel size must be greater than 0 and at most \(ModLimits.panelSize) points.")
    }
    return manifest
  }
}

struct ModFailure: LocalizedError {
  let message: String

  init(_ message: String) {
    self.message = message
  }

  var errorDescription: String? {
    message
  }
}
