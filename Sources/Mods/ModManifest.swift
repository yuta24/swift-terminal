import Foundation

public struct ModManifest: Decodable, Equatable, Sendable {
  public enum Placement: String, Decodable, Sendable {
    case right
    case bottom
    case none
  }

  public struct KeyBinding: Decodable, Equatable, Sendable {
    public let id: String
    public let key: ModShortcut
    public let title: String

    private enum CodingKeys: String, CodingKey { case id, key, title }

    public init(from decoder: any Decoder) throws {
      let fields = try decoder.container(keyedBy: CodingKeys.self)
      id = try fields.decode(String.self, forKey: .id)
      let spelling = try fields.decode(String.self, forKey: .key)
      title = try fields.decode(String.self, forKey: .title)
      guard !id.isEmpty, id.utf8.allSatisfy({ ModShortcut.isAlphanumeric($0) || $0 == 45 }) else {
        throw ModFailure("A key binding ID must contain only ASCII letters, digits, and hyphens.")
      }
      guard let shortcut = ModShortcut(spelling) else {
        throw ModFailure("Invalid shortcut '\(spelling)' for key binding '\(id)'. Include cmd and a supported key.")
      }
      guard !title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
        throw ModFailure("Key binding '\(id)' requires a nonempty title.")
      }
      key = shortcut
    }
  }

  public let id: String
  public let name: String
  public let api: Int
  public let place: Placement
  public let size: Double?
  public let keys: [KeyBinding]
  public let exec: [String]

  private enum CodingKeys: String, CodingKey { case id, name, api, place, size, keys, exec }

  public init(from decoder: any Decoder) throws {
    let fields = try decoder.container(keyedBy: CodingKeys.self)
    id = try fields.decode(String.self, forKey: .id)
    name = try fields.decode(String.self, forKey: .name)
    api = try fields.decode(Int.self, forKey: .api)
    place = try fields.decode(Placement.self, forKey: .place)
    size = try fields.decodeIfPresent(Double.self, forKey: .size)
    if place != .none {
      guard let size, size > 0, size <= Double(ModLimits.panelSize) else {
        throw ModFailure("Panel size must be greater than 0 and at most \(ModLimits.panelSize) points.")
      }
    }

    var bindings: [KeyBinding] = []
    var ids: Set<String> = []
    if fields.contains(.keys) {
      var values = try fields.nestedUnkeyedContainer(forKey: .keys)
      while !values.isAtEnd {
        guard bindings.count < ModLimits.keyBindings else {
          throw ModFailure("A mod can declare at most \(ModLimits.keyBindings) key bindings.")
        }
        let binding = try values.decode(KeyBinding.self)
        guard ids.insert(binding.id).inserted else {
          throw ModFailure("Duplicate key binding ID '\(binding.id)'.")
        }
        bindings.append(binding)
      }
    }
    keys = bindings
    exec = try Self.programs(in: fields)
  }

  private static func programs(in fields: KeyedDecodingContainer<CodingKeys>) throws -> [String] {
    guard fields.contains(.exec) else { return [] }
    var values = try fields.nestedUnkeyedContainer(forKey: .exec)
    var programs: [String] = []
    while !values.isAtEnd {
      guard programs.count < ModLimits.execDeclarations else {
        throw ModFailure("A mod can declare at most \(ModLimits.execDeclarations) programs.")
      }
      let name = try values.decode(String.self)
      guard ModExec.isProgramName(name), name.utf8.count <= ModLimits.stringBytes else {
        throw ModFailure("Exec declarations require program names, without paths.")
      }
      guard !programs.contains(name) else { throw ModFailure("Duplicate exec program '\(name)'.") }
      programs.append(name)
    }
    return programs
  }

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
