import CryptoKit
import Foundation
import TerminalSession

/// Maps Rex block IDs to the leaf UUIDs of a `SplitNode`. Rex block IDs are `block:<uuid>`, so the
/// leaf is that UUID and the ID can be rebuilt from a restored tree without any stored table.
public enum RexLeafID {
  public static func leaf(forBlock blockID: String) -> UUID {
    let text = blockID.hasPrefix("block:") ? String(blockID.dropFirst("block:".count)) : blockID
    if let uuid = UUID(uuidString: text) { return uuid }
    // Not a UUID (not seen so far): a stable one derived from the ID.
    let digest = Array(SHA256.hash(data: Data(blockID.utf8)).prefix(16))
    return UUID(uuid: (
      digest[0], digest[1], digest[2], digest[3], digest[4], digest[5], digest[6], digest[7],
      digest[8], digest[9], digest[10], digest[11], digest[12], digest[13], digest[14], digest[15]
    ))
  }

  public static func block(forLeaf leaf: UUID) -> String {
    "block:" + leaf.uuidString.lowercased()
  }
}

/// A Rex window's tiled layer as the app draws it. Built from `session.view`; never edited locally.
public struct RexWindowLayout: Equatable, Sendable {
  public var windowID: String?
  public var tree: SplitNode
  /// The window's focused block, if it is in the tiled layer.
  public var focusedLeaf: UUID?
  /// The tiled layer's zoomed block: draw it over the whole window, keep the layout.
  public var zoomedLeaf: UUID?
  /// Leaf to block ID, as the server wrote them.
  public var blockIDs: [UUID: String]
  public var labels: [UUID: String]
  /// Blocks in floating layers. Not drawn yet.
  public var floatingBlockCount: Int

  public var leaves: [UUID] {
    tree.allLeafIDs
  }
}

extension RexWindowLayout {
  /// The active window's tiled layer (or the window with this ID); nil when the session has no
  /// window or the tiled layer is empty.
  public static func make(from view: RexSessionView, windowID: String? = nil) -> Self? {
    let window = windowID.flatMap { id in view.windows.first { $0.windowID == id } } ?? view.activeWindow
    guard let window, let tiled = window.layers.first(where: \.isTiled) ?? window.layers.first,
          let root = tiled.layout, root != .null else { return nil }
    var blockIDs = [UUID: String]()
    guard let tree = node(root, into: &blockIDs) else { return nil }
    let labels = Dictionary(
      tiled.blocks.compactMap { block in block.label.map { (RexLeafID.leaf(forBlock: block.blockID), $0) } }
    ) { first, _ in first }
    let focused = window.focusedBlockID.map(RexLeafID.leaf(forBlock:)).flatMap { blockIDs[$0] == nil ? nil : $0 }
    let zoomed = window.effectiveTiledZoomedBlockID.map(RexLeafID.leaf(forBlock:))
      .flatMap { blockIDs[$0] == nil ? nil : $0 }
    let floating = window.layers.filter { !$0.isTiled }.reduce(0) { $0 + $1.blocks.count }
    return Self(
      windowID: window.windowID, tree: tree, focusedLeaf: focused, zoomedLeaf: zoomed,
      blockIDs: blockIDs, labels: labels, floatingBlockCount: floating
    )
  }

  private static func node(_ json: JSONValue, into blockIDs: inout [UUID: String]) -> SplitNode? {
    if let block = json["block_id"]?.string {
      let leaf = RexLeafID.leaf(forBlock: block)
      blockIDs[leaf] = block
      return .leaf(id: leaf)
    }
    guard let split = json["split"], split != .null,
          let before = split["before"].flatMap({ node($0, into: &blockIDs) }),
          let after = split["after"].flatMap({ node($0, into: &blockIDs) }) else { return nil }
    let ratio = split["ratio"]?.double ?? 0.5
    return .split(SplitNode.Split(
      direction: split["direction"]?.string == "vertical" ? .vertical : .horizontal,
      // A zero-size pane cannot be drawn or resized by dragging.
      ratio: CGFloat(ratio.isFinite ? min(max(ratio, 0.02), 0.98) : 0.5),
      left: before,
      right: after
    ))
  }
}

extension SplitNode {
  /// The first block on each side of the split, which is all `session.resize_pane` needs to
  /// find it.
  public func borderLeaves(of split: Split) -> (before: UUID, after: UUID)? {
    guard let before = split.left.allLeafIDs.first, let after = split.right.allLeafIDs.first else { return nil }
    return (before, after)
  }
}
