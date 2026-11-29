import Foundation

public enum RexAPI {
  public static let controlSubprotocol = "rex.control.v1"
  public static let dataSubprotocol = "rex.data.terminal.v1"
  public static let terminalCreator = "com.superlogical.terminal"
  public static let shellFlavor = "com.superlogical.terminal.shell"
  /// Control API revision this client was written against (revision 24 of the API document a Rex server serves).
  /// Older servers negotiate down to `minimumRevision`; newer ones translate to this one.
  public static let revision = 24
  /// Oldest revision this client still understands; the server picks the newest common one.
  public static let minimumRevision = 12
  /// The socket the Rex Mac app's bundled server listens on.
  public static var defaultSocketPath: String {
    FileManager.default.homeDirectoryForCurrentUser.path + "/Library/Application Support/rex/server.sock"
  }
}

public enum RexError: Error, Sendable, CustomStringConvertible {
  case timeout(String)
  case connectionClosed(String)
  /// The server closed the WebSocket with this status (other than 1000).
  case closed(code: UInt16, reason: String)
  /// The request was never sent: the connection was already gone. Safe to send again.
  case notSent(String)
  case protocolViolation(String)
  case remote(code: String, status: Int, message: String)
  case dataRejected(reason: UInt8)
  case snapshot(String)
  case notFound(String)
  /// The block exists but is not a terminal: it has no terminal stream to show.
  case notTerminal(blockID: String, flavor: String?)

  public var description: String {
    switch self {
    case let .timeout(what): "timeout: \(what)"
    case let .connectionClosed(what): "connection closed: \(what)"
    case let .closed(code, reason): "closed with status \(code) \(reason)"
    case let .notSent(what): "not sent: \(what)"
    case let .protocolViolation(what): "protocol violation: \(what)"
    case let .remote(code, status, message): "rex error \(code) (\(status)): \(message)"
    case let .dataRejected(reason): "data handshake rejected (reason 0x\(String(reason, radix: 16)))"
    case let .snapshot(what): "snapshot: \(what)"
    case let .notFound(what): "not found: \(what)"
    case let .notTerminal(blockID, flavor): "not a terminal block: \(blockID) (\(flavor ?? "unknown flavor"))"
    }
  }
}

/// The server's welcome. The reconnect token is a credential: it is kept internal and
/// never appears in `description`.
public struct RexWelcome: Sendable, CustomStringConvertible {
  public var clientID: String
  public var apiRevision: Int
  public var maxMessageBytes: Int
  /// True if this connection continued the client named by the hello's reconnect token.
  public var resumed = false
  var reconnectToken: String?

  public var description: String {
    "RexWelcome(client: \(clientID), api: \(apiRevision), maxMessageBytes: \(maxMessageBytes), resumed: \(resumed))"
  }

  static func parse(_ json: JSONValue) throws -> Self {
    guard json["protocol"]?.string == RexAPI.controlSubprotocol else {
      throw RexError.protocolViolation("welcome has an unexpected protocol")
    }
    let client = json["client"]
    return Self(
      clientID: client?["id"]?.string ?? "",
      apiRevision: json["api_revision"]?.int ?? 0,
      maxMessageBytes: json["limits"]?["max_message_bytes"]?.int ?? 65536,
      resumed: client?["resumed"]?.bool ?? false,
      reconnectToken: client?["reconnect_token"]?.string
    )
  }
}

// MARK: - Data connection handshake (binary, little-endian)

public enum RexDataHandshake {
  public struct Welcome: Sendable, Equatable {
    /// A credential for RESUME. Never log it.
    public var reconnectToken: Data
    public var resumeHoldMilliseconds: UInt32
    /// Authenticates the stream's own `rex1` APC messages.
    public var nonce: UInt64

    public init(reconnectToken: Data, resumeHoldMilliseconds: UInt32, nonce: UInt64) {
      self.reconnectToken = reconnectToken
      self.resumeHoldMilliseconds = resumeHoldMilliseconds
      self.nonce = nonce
    }
  }

  public enum Reply: Sendable, Equatable {
    case welcome(Welcome)
    case reject(reason: UInt8)
  }

  /// A ticket is 16 bytes as 22 unpadded base64url characters.
  public static func decodeTicket(_ ticket: String) throws -> Data {
    var base64 = ticket.replacingOccurrences(of: "-", with: "+").replacingOccurrences(of: "_", with: "/")
    while base64.count % 4 != 0 {
      base64 += "="
    }
    guard let data = Data(base64Encoded: base64), data.count == 16 else {
      throw RexError.protocolViolation("data ticket is not 16 bytes of base64url")
    }
    return data
  }

  /// HELLO: 0x01 then the 16 ticket bytes (17 bytes).
  public static func hello(ticket: String) throws -> Data {
    var data = Data([0x01])
    try data.append(decodeTicket(ticket))
    return data
  }

  /// RESUME: 0x02, the latest 16-byte reconnect token, then the exact count of stream bytes used.
  public static func resume(token: Data, bytesReceived: UInt64) -> Data {
    var data = Data([0x02])
    data.append(token)
    for shift in stride(from: 0, to: 64, by: 8) {
      data.append(UInt8((bytesReceived >> UInt64(shift)) & 0xFF))
    }
    return data
  }

  /// WELCOME is exactly 32 bytes: 0x81, token(16), 3 zero bytes, hold ms (u32), nonce (u64).
  /// REJECT is 0x82 plus a reason byte.
  public static func parseReply(_ data: Data) throws -> Reply {
    let bytes = [UInt8](data)
    guard let kind = bytes.first else { throw RexError.protocolViolation("empty data handshake reply") }
    if kind == 0x82 {
      guard bytes.count >= 2 else { throw RexError.protocolViolation("short REJECT") }
      return .reject(reason: bytes[1])
    }
    guard kind == 0x81, bytes.count == 32 else {
      throw RexError.protocolViolation("unexpected data handshake reply (kind \(kind), \(bytes.count) bytes)")
    }
    let hold = (0 ..< 4).reduce(UInt32(0)) { $0 | UInt32(bytes[20 + $1]) << UInt32(8 * $1) }
    let nonce = (0 ..< 8).reduce(UInt64(0)) { $0 | UInt64(bytes[24 + $1]) << UInt64(8 * $1) }
    guard nonce != 0 else { throw RexError.protocolViolation("WELCOME nonce is zero") }
    return .welcome(Welcome(reconnectToken: Data(bytes[1 ..< 17]), resumeHoldMilliseconds: hold, nonce: nonce))
  }
}

// MARK: - rex1 APC messages inside the terminal stream

public struct RexTheme: Sendable, Equatable {
  public var foreground: String?
  public var background: String?
  public var cursor: String?
  /// Entries like `index=RRGGBB`.
  public var palette: [String]
  public var scheme: String?
}

public enum RexStreamMessage: Sendable, Equatable {
  case resize(columns: Int, rows: Int, cellWidth: Int, cellHeight: Int, owner: String?)
  case theme(RexTheme)
  case childExited(exitCode: Int)
  case unknown(type: String)

  init?(json: JSONValue) {
    guard let type = json["type"]?.string else { return nil }
    func field(_ key: String) -> JSONValue? {
      json[key] ?? json["payload"]?[key]
    }
    switch type {
    case "resize":
      self = .resize(
        columns: field("cols")?.int ?? 0,
        rows: field("rows")?.int ?? 0,
        cellWidth: field("cell_width_px")?.int ?? 0,
        cellHeight: field("cell_height_px")?.int ?? 0,
        owner: field("owner")?.string
      )
    case "theme":
      self = .theme(RexTheme(
        foreground: field("foreground")?.string,
        background: field("background")?.string,
        cursor: field("cursor")?.string,
        palette: field("palette")?.array?.compactMap(\.string) ?? [],
        scheme: field("scheme")?.string
      ))
    case "child_exited":
      self = .childExited(exitCode: field("exit_code")?.int ?? 0)
    default:
      self = .unknown(type: type)
    }
  }
}

/// Splits the post-snapshot stream into bytes for the terminal and Rex's own messages.
///
/// A message is `ESC _ rex1;<nonce>;<json> ESC \`. One whose nonce differs was printed by a
/// program and is dropped. Every other escape sequence (including other APCs such as the
/// Kitty graphics protocol) is forwarded untouched. State carries across chunk boundaries.
public struct RexStreamFilter: Sendable {
  public struct Output: Sendable, Equatable {
    public var passthrough = Data()
    public var messages: [RexStreamMessage] = []
  }

  private enum State {
    case ground
    case escape
    case apc
    case apcEscape
  }

  public static let maxAPCBytes = 1 << 20
  private static let prefix = Array("rex1;".utf8)

  private var state = State.ground
  private var body = [UInt8]()
  private let nonce: [UInt8]

  public init(nonce: UInt64) {
    self.nonce = Array(String(nonce).utf8)
  }

  public mutating func consume(_ data: Data) -> Output {
    var output = Output()
    var pass = [UInt8]()
    pass.reserveCapacity(data.count)
    for byte in data {
      switch state {
      case .ground:
        if byte == 0x1B { state = .escape } else { pass.append(byte) }
      case .escape:
        handleEscape(byte, &pass)
      case .apc:
        if byte == 0x1B {
          state = .apcEscape
        } else {
          body.append(byte)
          if body.count > Self.maxAPCBytes {
            // Not one of ours; hand the opening to the terminal and stop buffering.
            pass.append(contentsOf: [0x1B, 0x5F])
            pass.append(contentsOf: body)
            body.removeAll(keepingCapacity: true)
            state = .ground
          }
        }
      case .apcEscape:
        if byte == 0x5C {
          finishAPC(&pass, &output)
          state = .ground
        } else {
          // ESC inside an APC that is not ST: the string is aborted.
          pass.append(contentsOf: [0x1B, 0x5F])
          pass.append(contentsOf: body)
          body.removeAll(keepingCapacity: true)
          state = .escape
          handleEscape(byte, &pass)
        }
      }
    }
    output.passthrough = Data(pass)
    return output
  }

  private mutating func handleEscape(_ byte: UInt8, _ pass: inout [UInt8]) {
    switch byte {
    case 0x5F:
      state = .apc
      body.removeAll(keepingCapacity: true)
    case 0x1B:
      pass.append(0x1B)
    default:
      pass.append(0x1B)
      pass.append(byte)
      state = .ground
    }
  }

  private mutating func finishAPC(_ pass: inout [UInt8], _ output: inout Output) {
    defer { body.removeAll(keepingCapacity: true) }
    guard body.starts(with: Self.prefix) else {
      pass.append(contentsOf: [0x1B, 0x5F])
      pass.append(contentsOf: body)
      pass.append(contentsOf: [0x1B, 0x5C])
      return
    }
    let rest = body.dropFirst(Self.prefix.count)
    guard let separator = rest.firstIndex(of: 0x3B) else { return }
    guard Array(rest[rest.startIndex ..< separator]) == nonce else { return }
    let json = Data(rest[rest.index(after: separator)...])
    guard let value = try? JSONValue.parse(json), let message = RexStreamMessage(json: value) else { return }
    output.messages.append(message)
  }
}

// MARK: - Keys

/// A `client.key` event: physical key (W3C code in snake_case) plus the text it typed.
public struct RexKeyEvent: Sendable, Equatable {
  public var key: String
  public var mods = ""
  public var consumedMods = ""
  public var text = ""
  public var unshiftedCodepoint = 0
  public var composing = false
  public var action = "press"

  public init(key: String, mods: String = "", consumedMods: String = "", text: String = "",
              unshiftedCodepoint: Int = 0, composing: Bool = false, action: String = "press") {
    self.key = key
    self.mods = mods
    self.consumedMods = consumedMods
    self.text = text
    self.unshiftedCodepoint = unshiftedCodepoint
    self.composing = composing
    self.action = action
  }

  public var json: JSONValue {
    .object([
      "key": .string(key),
      "mods": .string(mods),
      "consumed_mods": .string(consumedMods),
      "text": .string(text),
      "unshifted_codepoint": .int(unshiftedCodepoint),
      "composing": .bool(composing),
      "action": .string(action)
    ])
  }

  public static func named(_ key: String, mods: String = "") -> Self {
    Self(key: key, mods: mods)
  }

  public static func ctrl(_ letter: Character) -> Self? {
    guard let scalar = letter.lowercased().unicodeScalars.first, ("a" ... "z").contains(Character(scalar)) else {
      return nil
    }
    return Self(key: "key_\(Character(scalar))", mods: "ctrl", unshiftedCodepoint: Int(scalar.value))
  }

  private static let unshiftedPunctuation: [Character: String] = [
    "-": "minus", "=": "equal", "[": "bracket_left", "]": "bracket_right", "\\": "backslash",
    ";": "semicolon", "'": "quote", ",": "comma", ".": "period", "/": "slash", "`": "backquote"
  ]
  private static let shiftedPunctuation: [Character: (key: String, base: Character)] = [
    "_": ("minus", "-"), "+": ("equal", "="), "{": ("bracket_left", "["), "}": ("bracket_right", "]"),
    "|": ("backslash", "\\"), ":": ("semicolon", ";"), "\"": ("quote", "'"), "<": ("comma", ","),
    ">": ("period", "."), "?": ("slash", "/"), "~": ("backquote", "`"),
    "!": ("digit_1", "1"), "@": ("digit_2", "2"), "#": ("digit_3", "3"), "$": ("digit_4", "4"),
    "%": ("digit_5", "5"), "^": ("digit_6", "6"), "&": ("digit_7", "7"), "*": ("digit_8", "8"),
    "(": ("digit_9", "9"), ")": ("digit_0", "0")
  ]

  /// US-layout key event for one ASCII character, or nil if it needs another route.
  public static func character(_ character: Character) -> Self? {
    guard character.unicodeScalars.count == 1, let scalar = character.unicodeScalars.first, scalar.isASCII else {
      return nil
    }
    let value = Int(scalar.value)
    let text = String(character)
    switch character {
    case "\n", "\r": return named("enter")
    case "\t": return named("tab")
    case " ": return Self(key: "space", text: text, unshiftedCodepoint: value)
    case "a" ... "z":
      return Self(key: "key_\(text)", text: text, unshiftedCodepoint: value)
    case "A" ... "Z":
      return Self(key: "key_\(text.lowercased())", mods: "shift", consumedMods: "shift",
                  text: text, unshiftedCodepoint: value + 32)
    case "0" ... "9":
      return Self(key: "digit_\(text)", text: text, unshiftedCodepoint: value)
    default:
      if let key = unshiftedPunctuation[character] {
        return Self(key: key, text: text, unshiftedCodepoint: value)
      }
      if let shifted = shiftedPunctuation[character], let base = shifted.base.unicodeScalars.first {
        return Self(key: shifted.key, mods: "shift", consumedMods: "shift",
                    text: text, unshiftedCodepoint: Int(base.value))
      }
      return nil
    }
  }
}
