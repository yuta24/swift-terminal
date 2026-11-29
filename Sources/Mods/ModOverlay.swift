import Foundation

public struct ModOverlay: Equatable, Sendable {
  public struct Options: Equatable, Sendable {
    public enum Position: String, Sendable {
      case center
      case top
    }

    public let width: Double
    public let height: Double
    public let position: Position
  }

  public let id: UUID
  public let node: ModNode
  public let options: Options
}
