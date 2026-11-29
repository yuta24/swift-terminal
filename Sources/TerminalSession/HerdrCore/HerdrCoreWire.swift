import Foundation

enum HCError: Error, CustomStringConvertible {
  case disconnected
  case timedOut(String)
  case invalid(String)
  case rpc(String, String)

  var description: String {
    switch self {
    case .disconnected: "herdr-core に接続できません。hc server start で起動できます。"
    case let .timedOut(method): "herdr-core RPC timed out: \(method)"
    case let .invalid(message), let .rpc(_, message): message
    }
  }
}

struct HCFrame {
  struct Kind: RawRepresentable, Equatable {
    let rawValue: UInt8
    static let data = Self(rawValue: 0)
    static let credit = Self(rawValue: 1)
    static let close = Self(rawValue: 2)
    static let resize = Self(rawValue: 3)
    static let focus = Self(rawValue: 4)
    static let facts = Self(rawValue: 5)
    static let automaticInput = Self(rawValue: 6)
  }

  let channel: UInt32
  let kind: Kind
  let payload: Data
  static let limit = 16 << 20

  func encoded() -> Data {
    var bytes = Self.bytes(channel)
    bytes.append(kind.rawValue)
    bytes.append(Self.bytes(UInt32(payload.count)))
    bytes.append(payload)
    return bytes
  }

  static func bytes(_ value: some FixedWidthInteger) -> Data {
    withUnsafeBytes(of: value.littleEndian) { Data($0) }
  }

  static func integer<T: FixedWidthInteger>(_ data: Data, at offset: Int) -> T {
    data.withUnsafeBytes { T(littleEndian: $0.loadUnaligned(fromByteOffset: offset, as: T.self)) }
  }

  static func next(in buffer: inout Data) throws -> Self? {
    guard buffer.count >= 9 else { return nil }
    let length = Int(integer(buffer, at: 5) as UInt32)
    guard length <= limit else {
      throw HCError.invalid("Invalid herdr-core frame header")
    }
    guard buffer.count >= 9 + length else { return nil }
    let kind = Kind(rawValue: buffer[buffer.startIndex + 4])
    let result = Self(channel: integer(buffer, at: 0), kind: kind, payload: buffer.dropFirst(9).prefix(length))
    buffer = buffer.dropFirst(9 + length)
    return result
  }
}

public struct HerdrCoreReference: Codable, Hashable, Sendable {
  public let socketPath: String
  public let terminal: String
  public let label: String

  public init(socketPath: String, terminal: String, label: String) {
    self.socketPath = socketPath
    self.terminal = terminal
    self.label = label
  }
}
