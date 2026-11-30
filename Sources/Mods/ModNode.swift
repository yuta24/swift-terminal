public enum ModNode: Equatable, Sendable {
  public enum Direction: String, Sendable {
    case row
    case column
  }

  public enum Alignment: String, Sendable {
    case start
    case center
    case end
  }

  public enum TextStyle: String, Sendable {
    case body
    case caption
    case mono
  }

  public enum TextColor: String, Sendable {
    case primary
    case secondary
    case accent
    case red
    case green
    case yellow
    case blue
    case purple
  }

  public enum ButtonStyle: String, Sendable {
    case plain
    case bordered
  }

  public enum CodeLanguage: String, Sendable {
    case plain
    case diff
  }

  public struct Input: Equatable, Sendable {
    public let path: [UInt32]
    public let value: String
    public let placeholder: String
    public let autofocus: Bool
    public let revision: UInt64
  }

  public enum InputAction: Equatable, Sendable {
    case change
    case submit
  }

  case box(direction: Direction, gap: Double, padding: Double, align: Alignment, children: [Self])
  case text(String, style: TextStyle, color: TextColor, lineLimit: Int? = nil)
  case button(label: String, handlerID: UInt64, style: ButtonStyle? = nil)
  case input(Input)
  case scroll(maxHeight: Double?, children: [Self])
  case code(String, language: CodeLanguage)
}
