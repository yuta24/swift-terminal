import Foundation

/// Minimal JSON tree for Rex control messages, whose payload shapes vary per method.
public enum JSONValue: Sendable, Equatable {
  case null
  case bool(Bool)
  case int(Int)
  case double(Double)
  case string(String)
  case array([Self])
  case object([String: Self])
}

extension JSONValue: Codable {
  public init(from decoder: Decoder) throws {
    let container = try decoder.singleValueContainer()
    if container.decodeNil() {
      self = .null
    } else if let value = try? container.decode(Bool.self) {
      self = .bool(value)
    } else if let value = try? container.decode(Int.self) {
      self = .int(value)
    } else if let value = try? container.decode(Double.self) {
      self = .double(value)
    } else if let value = try? container.decode(String.self) {
      self = .string(value)
    } else if let value = try? container.decode([JSONValue].self) {
      self = .array(value)
    } else {
      self = try .object(container.decode([String: JSONValue].self))
    }
  }

  public func encode(to encoder: Encoder) throws {
    var container = encoder.singleValueContainer()
    switch self {
    case .null: try container.encodeNil()
    case let .bool(value): try container.encode(value)
    case let .int(value): try container.encode(value)
    case let .double(value): try container.encode(value)
    case let .string(value): try container.encode(value)
    case let .array(value): try container.encode(value)
    case let .object(value): try container.encode(value)
    }
  }
}

extension JSONValue {
  public subscript(_ key: String) -> JSONValue? {
    if case let .object(object) = self { return object[key] }
    return nil
  }

  public var string: String? {
    if case let .string(value) = self { return value }
    return nil
  }

  public var int: Int? {
    switch self {
    case let .int(value): value
    case let .double(value): Int(exactly: value)
    default: nil
    }
  }

  public var double: Double? {
    switch self {
    case let .int(value): Double(value)
    case let .double(value): value
    default: nil
    }
  }

  public var bool: Bool? {
    if case let .bool(value) = self { return value }
    return nil
  }

  public var array: [JSONValue]? {
    if case let .array(value) = self { return value }
    return nil
  }

  public var object: [String: JSONValue]? {
    if case let .object(value) = self { return value }
    return nil
  }

  public static func parse(_ data: Data) throws -> JSONValue {
    try JSONDecoder().decode(JSONValue.self, from: data)
  }

  public func serialized() throws -> Data {
    let encoder = JSONEncoder()
    encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
    return try encoder.encode(self)
  }
}
