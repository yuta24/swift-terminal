// These spellings preserve the existing public callback API.
// swiftlint:disable identifier_name type_name
/// Compatibility names retained for the public split callbacks, now owned by Terminal.
public enum ghostty_action_split_direction_e: Sendable {
  case right, down, left, up
}

public let GHOSTTY_SPLIT_DIRECTION_RIGHT = ghostty_action_split_direction_e.right
public let GHOSTTY_SPLIT_DIRECTION_DOWN = ghostty_action_split_direction_e.down
public let GHOSTTY_SPLIT_DIRECTION_LEFT = ghostty_action_split_direction_e.left
public let GHOSTTY_SPLIT_DIRECTION_UP = ghostty_action_split_direction_e.up
public enum ghostty_action_goto_split_e: Sendable {
  case next, previous, left, right, up, down
}

public let GHOSTTY_GOTO_SPLIT_NEXT = ghostty_action_goto_split_e.next
public let GHOSTTY_GOTO_SPLIT_PREVIOUS = ghostty_action_goto_split_e.previous
public let GHOSTTY_GOTO_SPLIT_LEFT = ghostty_action_goto_split_e.left
public let GHOSTTY_GOTO_SPLIT_RIGHT = ghostty_action_goto_split_e.right
public let GHOSTTY_GOTO_SPLIT_UP = ghostty_action_goto_split_e.up
public let GHOSTTY_GOTO_SPLIT_DOWN = ghostty_action_goto_split_e.down

// swiftlint:enable identifier_name type_name
