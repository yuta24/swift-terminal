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
