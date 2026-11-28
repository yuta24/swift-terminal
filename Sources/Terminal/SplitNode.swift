import Foundation

/// ペイン分割の二分木を表す。
///
/// 各ノードは単一のターミナルビュー（リーフ）か、
/// 水平/垂直に分割された2つの子ノード（スプリット）のいずれか。
indirect public enum SplitNode {
  case leaf(id: UUID)
  case split(Split)

  public struct Split {
    public let direction: Direction
    public var ratio: CGFloat
    public var left: SplitNode
    public var right: SplitNode

    public init(direction: Direction, ratio: CGFloat, left: SplitNode, right: SplitNode) {
      self.direction = direction
      self.ratio = ratio
      self.left = left
      self.right = right
    }
  }

  public enum Direction {
    case horizontal
    case vertical
  }
}

// MARK: - Tree Operations

extension SplitNode {
  /// 指定された ID のリーフを、新しいスプリットに置き換える。
  /// 元のリーフは一方の子となり、新しいリーフが他方に入る。
  public func inserting(
    newID: UUID,
    at targetID: UUID,
    direction: Direction,
    placeNewRight: Bool = true
  ) -> SplitNode {
    switch self {
    case let .leaf(id):
      guard id == targetID else { return self }
      let existing = Self.leaf(id: id)
      let new = Self.leaf(id: newID)
      return .split(Split(
        direction: direction,
        ratio: 0.5,
        left: placeNewRight ? existing : new,
        right: placeNewRight ? new : existing
      ))

    case var .split(s):
      s.left = s.left.inserting(
        newID: newID, at: targetID, direction: direction,
        placeNewRight: placeNewRight
      )
      s.right = s.right.inserting(
        newID: newID, at: targetID, direction: direction,
        placeNewRight: placeNewRight
      )
      return .split(s)
    }
  }

  /// 指定された ID のリーフを削除し、兄弟ノードを昇格させる。
  /// ルートがリーフの場合は nil を返す。
  public func removing(_ targetID: UUID) -> SplitNode? {
    switch self {
    case let .leaf(id):
      return id == targetID ? nil : self

    case let .split(s):
      if case let .leaf(leftID) = s.left, leftID == targetID {
        return s.right
      }
      if case let .leaf(rightID) = s.right, rightID == targetID {
        return s.left
      }
      var updated = s
      if let newLeft = s.left.removing(targetID) {
        updated.left = newLeft
      }
      if let newRight = s.right.removing(targetID) {
        updated.right = newRight
      }
      return .split(updated)
    }
  }

  /// 指定されたリーフの最も近い兄弟サブツリー内のリーフ ID を返す。
  public func siblingLeafID(of targetID: UUID) -> UUID? {
    guard case let .split(s) = self else { return nil }
    if let found = s.left.siblingLeafID(of: targetID)
      ?? s.right.siblingLeafID(of: targetID) {
      return found
    }
    if s.left.contains(targetID) {
      return s.right.allLeafIDs.first
    }
    if s.right.contains(targetID) {
      return s.left.allLeafIDs.last
    }
    return nil
  }

  /// ツリー内のすべてのリーフ ID を深さ優先順で返す。
  public var allLeafIDs: [UUID] {
    switch self {
    case let .leaf(id):
      [id]
    case let .split(s):
      s.left.allLeafIDs + s.right.allLeafIDs
    }
  }

  /// 指定された ID を含むか判定する。
  public func contains(_ id: UUID) -> Bool {
    switch self {
    case let .leaf(leafID):
      leafID == id
    case let .split(s):
      s.left.contains(id) || s.right.contains(id)
    }
  }

  /// 指定された ID の次のリーフ ID を返す（循環）。
  public func nextLeaf(after id: UUID) -> UUID? {
    let ids = allLeafIDs
    guard let index = ids.firstIndex(of: id) else { return nil }
    return ids[(index + 1) % ids.count]
  }

  /// 指定された ID の前のリーフ ID を返す（循環）。
  public func previousLeaf(before id: UUID) -> UUID? {
    let ids = allLeafIDs
    guard let index = ids.firstIndex(of: id) else { return nil }
    return ids[(index - 1 + ids.count) % ids.count]
  }
}

// MARK: - Directional Navigation

extension SplitNode {
  public enum NavigationDirection {
    case left, right, up, down
  }

  public func directionalLeaf(from id: UUID, direction: NavigationDirection) -> UUID? {
    guard let path = pathToLeaf(id) else { return nil }

    let (requiredDirection, requiredSide): (Direction, ChildSide) = switch direction {
    case .left: (.horizontal, .right)
    case .right: (.horizontal, .left)
    case .up: (.vertical, .right)
    case .down: (.vertical, .left)
    }

    for i in stride(from: path.count - 1, through: 0, by: -1) {
      let (split, childSide) = path[i]
      if split.direction == requiredDirection, childSide == requiredSide {
        let target = childSide == .right ? split.left : split.right
        let subPath = Array(path[(i + 1)...])
        return target.closestLeaf(toward: direction, subPath: subPath)
      }
    }
    return nil
  }

  private func closestLeaf(
    toward direction: NavigationDirection,
    subPath: [(split: Split, childSide: ChildSide)]
  ) -> UUID? {
    switch self {
    case let .leaf(id):
      return id
    case let .split(s):
      let navigatingAxis: Direction = switch direction {
      case .left, .right: .horizontal
      case .up, .down: .vertical
      }

      if s.direction == navigatingAxis {
        let child: SplitNode = switch direction {
        case .left, .up: s.right
        case .right, .down: s.left
        }
        return child.closestLeaf(toward: direction, subPath: subPath)
      } else {
        if let idx = subPath.firstIndex(where: { $0.split.direction == s.direction }) {
          let child = subPath[idx].childSide == .left ? s.left : s.right
          return child.closestLeaf(toward: direction, subPath: Array(subPath[(idx + 1)...]))
        }
        return s.left.closestLeaf(toward: direction, subPath: subPath)
      }
    }
  }

  private enum ChildSide {
    case left, right
  }

  private func pathToLeaf(_ id: UUID) -> [(split: Split, childSide: ChildSide)]? {
    switch self {
    case let .leaf(leafID):
      return leafID == id ? [] : nil
    case let .split(s):
      if let subPath = s.left.pathToLeaf(id) {
        return [(split: s, childSide: .left)] + subPath
      }
      if let subPath = s.right.pathToLeaf(id) {
        return [(split: s, childSide: .right)] + subPath
      }
      return nil
    }
  }
}

// MARK: - Ratio Update

extension SplitNode {
  /// 左の子にターゲット ID を含むスプリットの比率を更新する。
  public mutating func updateRatio(_ ratio: CGFloat, forSplitWithLeftContaining id: UUID) {
    guard case var .split(s) = self else { return }
    if s.left.contains(id) {
      s.ratio = ratio
      self = .split(s)
      return
    }
    s.left.updateRatio(ratio, forSplitWithLeftContaining: id)
    s.right.updateRatio(ratio, forSplitWithLeftContaining: id)
    self = .split(s)
  }
}

// MARK: - Codable

extension SplitNode.Direction: Codable, Sendable, Equatable {}

extension SplitNode.Split: Codable, Sendable, Equatable {}

extension SplitNode: Codable, Sendable, Equatable {
  private enum CodingKeys: String, CodingKey {
    case type, id, split
  }

  private enum NodeType: String, Codable {
    case leaf, split
  }

  public init(from decoder: any Decoder) throws {
    let container = try decoder.container(keyedBy: CodingKeys.self)
    let type = try container.decode(NodeType.self, forKey: .type)
    switch type {
    case .leaf:
      let id = try container.decode(UUID.self, forKey: .id)
      self = .leaf(id: id)
    case .split:
      let split = try container.decode(Split.self, forKey: .split)
      self = .split(split)
    }
  }

  public func encode(to encoder: any Encoder) throws {
    var container = encoder.container(keyedBy: CodingKeys.self)
    switch self {
    case let .leaf(id):
      try container.encode(NodeType.leaf, forKey: .type)
      try container.encode(id, forKey: .id)
    case let .split(split):
      try container.encode(NodeType.split, forKey: .type)
      try container.encode(split, forKey: .split)
    }
  }
}
