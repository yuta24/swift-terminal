import CryptoKit
import Foundation

// RFC 6455 framing. Foundation Network.framework cannot put a WebSocket on a Unix-domain
// socket endpoint with a request path, and URLSession has no Unix sockets at all, so the
// Rex client speaks the (small) client side of the protocol over a raw byte stream.
// permessage-deflate is never offered; Rex works with or without it.

public enum WebSocketOpcode: UInt8, Sendable {
  case continuation = 0x0
  case text = 0x1
  case binary = 0x2
  case close = 0x8
  case ping = 0x9
  case pong = 0xA
}

public struct WebSocketFrame: Sendable, Equatable {
  public var fin: Bool
  public var opcode: UInt8
  public var payload: Data
}

public enum WebSocketError: Error, Sendable, Equatable {
  case protocolViolation(String)
  case frameTooLarge(Int)
  case handshakeFailed(String)
}

public enum WebSocketFrameEncoder {
  /// One final, masked client frame (clients must mask every frame).
  public static func encode(opcode: WebSocketOpcode, payload: Data, maskKey: [UInt8]) -> Data {
    precondition(maskKey.count == 4, "mask key is 4 bytes")
    var out = Data()
    out.append(0x80 | opcode.rawValue)
    let count = payload.count
    if count < 126 {
      out.append(0x80 | UInt8(count))
    } else if count <= 0xFFFF {
      out.append(0x80 | 126)
      out.append(UInt8(count >> 8))
      out.append(UInt8(count & 0xFF))
    } else {
      out.append(0x80 | 127)
      for shift in stride(from: 56, through: 0, by: -8) {
        out.append(UInt8((UInt64(count) >> UInt64(shift)) & 0xFF))
      }
    }
    out.append(contentsOf: maskKey)
    var index = 0
    for byte in payload {
      out.append(byte ^ maskKey[index & 3])
      index += 1
    }
    return out
  }

  public static func randomMaskKey() -> [UInt8] {
    (0 ..< 4).map { _ in UInt8.random(in: 0 ... 255) }
  }

  public static func closePayload(code: UInt16, reason: String = "") -> Data {
    var data = Data([UInt8(code >> 8), UInt8(code & 0xFF)])
    data.append(Data(reason.utf8.prefix(123)))
    return data
  }
}

/// Incremental frame parser. Feed it bytes as they arrive; it yields complete frames.
public struct WebSocketFrameDecoder: Sendable {
  private var buffer = [UInt8]()
  private var head = 0
  public var maxPayload: Int

  public init(maxPayload: Int = 16 << 20) {
    self.maxPayload = maxPayload
  }

  public mutating func append(_ data: Data) {
    buffer.append(contentsOf: data)
  }

  private func lengthAndOffset(second: UInt8, available: Int) throws -> (length: Int, offset: Int)? {
    switch second & 0x7F {
    case 126:
      guard available >= 4 else { return nil }
      return (Int(buffer[head + 2]) << 8 | Int(buffer[head + 3]), 4)
    case 127:
      guard available >= 10 else { return nil }
      var value: UInt64 = 0
      for index in 0 ..< 8 {
        value = value << 8 | UInt64(buffer[head + 2 + index])
      }
      guard value <= UInt64(maxPayload) else { throw WebSocketError.frameTooLarge(Int(clamping: value)) }
      return (Int(value), 10)
    default:
      return (Int(second & 0x7F), 2)
    }
  }

  public mutating func nextFrame() throws -> WebSocketFrame? {
    let available = buffer.count - head
    guard available >= 2 else { return nil }
    let first = buffer[head]
    let second = buffer[head + 1]
    guard first & 0x70 == 0 else { throw WebSocketError.protocolViolation("reserved bits set") }
    let masked = second & 0x80 != 0
    guard let sizes = try lengthAndOffset(second: second, available: available) else { return nil }
    let length = sizes.length
    var offset = sizes.offset
    guard length <= maxPayload else { throw WebSocketError.frameTooLarge(length) }
    var maskKey = [UInt8]()
    if masked {
      guard available >= offset + 4 else { return nil }
      maskKey = Array(buffer[head + offset ..< head + offset + 4])
      offset += 4
    }
    guard available >= offset + length else { return nil }
    var payload = Array(buffer[head + offset ..< head + offset + length])
    if masked {
      for index in payload.indices {
        payload[index] ^= maskKey[index & 3]
      }
    }
    head += offset + length
    if head == buffer.count {
      buffer.removeAll(keepingCapacity: true)
      head = 0
    } else if head > 1 << 16 {
      buffer.removeFirst(head)
      head = 0
    }
    let opcode = first & 0x0F
    if opcode >= 0x8, first & 0x80 == 0 || length > 125 {
      throw WebSocketError.protocolViolation("invalid control frame")
    }
    return WebSocketFrame(fin: first & 0x80 != 0, opcode: opcode, payload: Data(payload))
  }
}

public enum WebSocketMessage: Sendable, Equatable {
  case text(String)
  case binary(Data)
  case ping(Data)
  case pong(Data)
  case close(code: UInt16?, reason: String)
}

/// Joins fragmented data frames into messages and decodes control frames.
public struct WebSocketMessageAssembler: Sendable {
  private var opcode: UInt8?
  private var fragments = Data()

  public init() {}

  public mutating func push(_ frame: WebSocketFrame) throws -> WebSocketMessage? {
    switch frame.opcode {
    case 0x8:
      let bytes = [UInt8](frame.payload)
      guard bytes.count >= 2 else { return .close(code: nil, reason: "") }
      let code = UInt16(bytes[0]) << 8 | UInt16(bytes[1])
      return .close(code: code, reason: String(bytes: bytes.dropFirst(2), encoding: .utf8) ?? "")
    case 0x9:
      return .ping(frame.payload)
    case 0xA:
      return .pong(frame.payload)
    case 0x1, 0x2:
      guard opcode == nil else { throw WebSocketError.protocolViolation("data frame inside a fragmented message") }
      if frame.fin { return try make(frame.opcode, frame.payload) }
      opcode = frame.opcode
      fragments = frame.payload
      return nil
    case 0x0:
      guard let started = opcode else { throw WebSocketError.protocolViolation("unexpected continuation") }
      fragments.append(frame.payload)
      guard frame.fin else { return nil }
      let data = fragments
      opcode = nil
      fragments = Data()
      return try make(started, data)
    default:
      throw WebSocketError.protocolViolation("unknown opcode \(frame.opcode)")
    }
  }

  private func make(_ opcode: UInt8, _ data: Data) throws -> WebSocketMessage {
    if opcode == 0x1 {
      guard let text = String(data: data, encoding: .utf8) else {
        throw WebSocketError.protocolViolation("text message is not UTF-8")
      }
      return .text(text)
    }
    return .binary(data)
  }
}

public enum WebSocketHandshake {
  static let guid = "258EAFA5-E914-47DA-95CA-C5AB0DC85B11"

  public static func makeKey() -> String {
    Data((0 ..< 16).map { _ in UInt8.random(in: 0 ... 255) }).base64EncodedString()
  }

  public static func acceptValue(for key: String) -> String {
    Data(Insecure.SHA1.hash(data: Data((key + guid).utf8))).base64EncodedString()
  }

  public static func request(path: String, host: String, key: String, subprotocol: String) -> Data {
    let lines = [
      "GET \(path) HTTP/1.1",
      "Host: \(host)",
      "Upgrade: websocket",
      "Connection: Upgrade",
      "Sec-WebSocket-Key: \(key)",
      "Sec-WebSocket-Version: 13",
      "Sec-WebSocket-Protocol: \(subprotocol)",
      "", ""
    ]
    return Data(lines.joined(separator: "\r\n").utf8)
  }

  /// Validates the upgrade response. Returns the number of bytes it occupies, or nil if the
  /// response head is not complete yet. Bytes after it belong to the frame decoder.
  public static func consumeResponse(_ data: Data, key: String, subprotocol: String) throws -> Int? {
    let terminator = Data("\r\n\r\n".utf8)
    guard let range = data.range(of: terminator) else {
      if data.count > 16 << 10 { throw WebSocketError.handshakeFailed("response head too large") }
      return nil
    }
    let head = String(bytes: data[data.startIndex ..< range.lowerBound], encoding: .utf8) ?? ""
    var lines = head.components(separatedBy: "\r\n")
    let status = lines.removeFirst()
    let parts = status.split(separator: " ", maxSplits: 2)
    guard parts.count >= 2, parts[1] == "101" else {
      throw WebSocketError.handshakeFailed("unexpected status line: \(status)")
    }
    var headers = [String: String]()
    for line in lines {
      guard let colon = line.firstIndex(of: ":") else { continue }
      let name = line[line.startIndex ..< colon].lowercased()
      headers[name] = line[line.index(after: colon)...].trimmingCharacters(in: .whitespaces)
    }
    guard headers["sec-websocket-accept"] == acceptValue(for: key) else {
      throw WebSocketError.handshakeFailed("Sec-WebSocket-Accept mismatch")
    }
    guard headers["sec-websocket-protocol"] == subprotocol else {
      throw WebSocketError.handshakeFailed("server did not select subprotocol \(subprotocol)")
    }
    return range.upperBound - data.startIndex
  }
}
