// These spellings preserve the existing public callback API.
// swiftlint:disable identifier_name type_name

/// Compatibility value for split callbacks, including the former C enum raw values.
public struct ghostty_action_split_direction_e: RawRepresentable, Hashable, Sendable {
  public let rawValue: UInt32
  public init(rawValue: UInt32) {
    self.rawValue = rawValue
  }

  public static let right = Self(rawValue: 0)
  public static let down = Self(rawValue: 1)
  public static let left = Self(rawValue: 2)
  public static let up = Self(rawValue: 3)
}

public let GHOSTTY_SPLIT_DIRECTION_RIGHT = ghostty_action_split_direction_e.right
public let GHOSTTY_SPLIT_DIRECTION_DOWN = ghostty_action_split_direction_e.down
public let GHOSTTY_SPLIT_DIRECTION_LEFT = ghostty_action_split_direction_e.left
public let GHOSTTY_SPLIT_DIRECTION_UP = ghostty_action_split_direction_e.up

/// Compatibility value for focus navigation callbacks. Unknown raw values remain representable.
public struct ghostty_action_goto_split_e: RawRepresentable, Hashable, Sendable {
  public let rawValue: UInt32
  public init(rawValue: UInt32) {
    self.rawValue = rawValue
  }

  public static let previous = Self(rawValue: 0)
  public static let next = Self(rawValue: 1)
  public static let up = Self(rawValue: 2)
  public static let left = Self(rawValue: 3)
  public static let down = Self(rawValue: 4)
  public static let right = Self(rawValue: 5)
}

public let GHOSTTY_GOTO_SPLIT_NEXT = ghostty_action_goto_split_e.next
public let GHOSTTY_GOTO_SPLIT_PREVIOUS = ghostty_action_goto_split_e.previous
public let GHOSTTY_GOTO_SPLIT_LEFT = ghostty_action_goto_split_e.left
public let GHOSTTY_GOTO_SPLIT_RIGHT = ghostty_action_goto_split_e.right
public let GHOSTTY_GOTO_SPLIT_UP = ghostty_action_goto_split_e.up
public let GHOSTTY_GOTO_SPLIT_DOWN = ghostty_action_goto_split_e.down

// swiftlint:enable identifier_name type_name
