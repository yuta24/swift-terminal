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
  }

  case box(direction: Direction, gap: Double, padding: Double, align: Alignment, children: [Self])
  case text(String, style: TextStyle, color: TextColor)
  case button(label: String, handlerID: UInt64)
}
