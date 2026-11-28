import Foundation
@testable import Terminal
@testable import TerminalSession
import Testing

@Suite("Rex layout to SplitNode")
struct RexLayoutTests {
  static let a = "block:0a000000-0000-4000-8000-000000000001"
  static let b = "block:0a000000-0000-4000-8000-000000000002"
  static let c = "block:0a000000-0000-4000-8000-000000000003"
  static let d = "block:0a000000-0000-4000-8000-000000000004"

  static func terminal(_ id: String) -> String {
    #"{"block_id":"\#(id)","creator_name":"com.superlogical.terminal","label":"L-\#(id.suffix(1))"}"#
  }

  /// A | (B over C), A takes 30%, B takes 60% of the right side; D floats; focus on C.
  static func fixture(zoomed: String? = nil, tiledZoomed: String? = nil, focused: String = c,
                      revision: Int = 5) -> String {
    let zoom = zoomed.map { #","zoomed_block_id":"\#($0)""# } ?? ""
    let tiledZoom = tiledZoomed.map { #","tiled_zoomed_block_id":"\#($0)""# } ?? ""
    return """
    {"revision":\(revision),"session_id":"session:s","label":"work","active_window_id":"window:1","windows":[
     {"window_id":"window:0","label":"other","layers":[
       {"kind":"tiled","bounds":[0,0,1,1],"layout":{"rect":[0,0,1,1],"block_id":"block:other"},"blocks":[]}]},
     {"window_id":"window:1","label":"main","focused_block_id":"\(focused)"\(zoom)\(tiledZoom),"layers":[
      {"layer_id":"layer:t","kind":"tiled","bounds":[0,0,1,1],"layout":
        {"rect":[0,0,1,1],"split":{"split_id":"split:1","direction":"horizontal","ratio":0.3,
          "before":{"rect":[0,0,0.3,1],"block_id":"\(a)"},
          "after":{"rect":[0.3,0,0.7,1],"split":{"split_id":"split:2","direction":"vertical","ratio":0.6,
            "before":{"rect":[0.3,0,0.7,0.6],"block_id":"\(b)"},
            "after":{"rect":[0.3,0.6,0.7,0.4],"block_id":"\(c)"}}}}},
       "blocks":[\(terminal(a)),\(terminal(b)),\(terminal(c))]},
      {"layer_id":"layer:f","kind":"floating","bounds":[0.1,0.1,0.5,0.5],"layout":
        {"rect":[0.1,0.1,0.5,0.5],"block_id":"\(d)"},"blocks":[\(terminal(d))]}]}]}
    """
  }

  static func layout(_ json: String) throws -> RexWindowLayout {
    let view = try RexSessionView(json: JSONValue.parse(Data(json.utf8)))
    return try #require(RexWindowLayout.make(from: view))
  }

  @Test func convertsNestedSplitsWithDirectionsAndRatios() throws {
    let layout = try Self.layout(Self.fixture())
    let leafA = RexLeafID.leaf(forBlock: Self.a), leafB = RexLeafID.leaf(forBlock: Self.b)
    let leafC = RexLeafID.leaf(forBlock: Self.c)
    let expected = SplitNode.split(.init(
      direction: .horizontal, ratio: 0.3, left: .leaf(id: leafA),
      right: .split(.init(direction: .vertical, ratio: 0.6, left: .leaf(id: leafB), right: .leaf(id: leafC)))
    ))
    #expect(layout.tree == expected)
    #expect(layout.leaves == [leafA, leafB, leafC]) // before ahead of after
    #expect(layout.windowID == "window:1") // the active window, not the first
    #expect(layout.blockIDs[leafB] == Self.b)
    #expect(layout.labels[leafA] == "L-1")
  }

  @Test func floatingLayersAreCountedNotDrawn() throws {
    let layout = try Self.layout(Self.fixture())
    #expect(layout.floatingBlockCount == 1)
    #expect(!layout.leaves.contains(RexLeafID.leaf(forBlock: Self.d)))
  }

  @Test func focusFollowsTheWindowAndIgnoresFloatingBlocks() throws {
    #expect(try Self.layout(Self.fixture()).focusedLeaf == RexLeafID.leaf(forBlock: Self.c))
    #expect(try Self.layout(Self.fixture(focused: Self.a)).focusedLeaf == RexLeafID.leaf(forBlock: Self.a))
    #expect(try Self.layout(Self.fixture(focused: Self.d)).focusedLeaf == nil)
  }

  @Test func zoomUsesTiledZoomedBlockIDAndFallsBack() throws {
    let leafB = RexLeafID.leaf(forBlock: Self.b)
    #expect(try Self.layout(Self.fixture()).zoomedLeaf == nil)
    // Revision 24: the tiled zoom is its own field, even while a floating block has focus.
    #expect(try Self.layout(Self.fixture(zoomed: Self.d, tiledZoomed: Self.b, focused: Self.d)).zoomedLeaf == leafB)
    // Older servers: zoomed_block_id is the tiled one when it sits in the tiled layer...
    #expect(try Self.layout(Self.fixture(zoomed: Self.b)).zoomedLeaf == leafB)
    // ...and a zoomed floating block is not a tiled zoom.
    #expect(try Self.layout(Self.fixture(zoomed: Self.d)).zoomedLeaf == nil)
    // The tree is unchanged by zoom: layouts keep their sizes.
    #expect(try Self.layout(Self.fixture(tiledZoomed: Self.b)).tree == (Self.layout(Self.fixture())).tree)
  }

  @Test func emptyOrMissingLayoutsGiveNil() throws {
    func make(_ json: String) throws -> RexWindowLayout? {
      try RexWindowLayout.make(from: RexSessionView(json: JSONValue.parse(Data(json.utf8))))
    }
    #expect(try make(#"{"revision":1,"windows":[]}"#) == nil)
    let nullLayout = #"{"windows":[{"window_id":"w","layers":[{"kind":"tiled","layout":null,"blocks":[]}]}]}"#
    #expect(try make(nullLayout) == nil)
    // A split with a missing side is malformed, not half-drawn.
    let broken = """
    {"windows":[{"window_id":"w","layers":[{"kind":"tiled","layout":{"split":{"direction":"horizontal",
     "ratio":0.5,"before":{"block_id":"block:x"}}}}]}]}
    """
    #expect(try make(broken) == nil)
  }

  @Test func ratiosAreKeptDrawable() throws {
    func ratio(_ value: String) throws -> CGFloat {
      let json = """
      {"windows":[{"window_id":"w","layers":[{"kind":"tiled","layout":{"split":{"direction":"vertical","ratio":\(value),
       "before":{"block_id":"\(Self.a)"},"after":{"block_id":"\(Self.b)"}}},"blocks":[]}]}]}
      """
      guard case let .split(split) = try Self.layout(json).tree else { Issue.record("not a split")
        return 0
      }
      #expect(split.direction == .vertical)
      return split.ratio
    }
    #expect(try ratio("0.25") == 0.25)
    #expect(try ratio("0") == 0.02)
    #expect(try ratio("1") == 0.98)
  }

  @Test func leafIDsRoundTripWithoutATable() {
    #expect(RexLeafID.block(forLeaf: RexLeafID.leaf(forBlock: Self.a)) == Self.a)
    let upper = "block:" + Self.a.dropFirst(6).uppercased()
    #expect(RexLeafID.leaf(forBlock: Self.a) == RexLeafID.leaf(forBlock: upper))
    // An ID that is not a UUID still maps to one stable leaf.
    #expect(RexLeafID.leaf(forBlock: "block:odd") == RexLeafID.leaf(forBlock: "block:odd"))
    #expect(RexLeafID.leaf(forBlock: "block:odd") != RexLeafID.leaf(forBlock: "block:even"))
  }

  @Test func borderLeavesNameTheTwoSidesOfASplit() throws {
    let layout = try Self.layout(Self.fixture())
    guard case let .split(outer) = layout.tree, case let .split(inner) = outer.right else {
      Issue.record("unexpected tree")
      return
    }
    let leafA = RexLeafID.leaf(forBlock: Self.a), leafB = RexLeafID.leaf(forBlock: Self.b)
    let leafC = RexLeafID.leaf(forBlock: Self.c)
    #expect(layout.tree.borderLeaves(of: outer)?.before == leafA)
    #expect(layout.tree.borderLeaves(of: outer)?.after == leafB)
    #expect(layout.tree.borderLeaves(of: inner)?.before == leafB)
    #expect(layout.tree.borderLeaves(of: inner)?.after == leafC)
  }
}
