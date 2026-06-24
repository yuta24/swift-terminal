// swiftlint:disable file_length
import Foundation
@testable import Terminal
import Testing

@Suite("SplitNode")
struct SplitNodeTests { // swiftlint:disable:this type_body_length
  let a = UUID()
  let b = UUID()
  let c = UUID()
  let d = UUID()

  // MARK: - inserting

  @Suite("inserting")
  struct InsertingTests {
    let a = UUID()
    let b = UUID()

    @Test("inserts right of target leaf")
    func insertRight() {
      let tree = SplitNode.leaf(id: a)
      let result = tree.inserting(newID: b, at: a, direction: .horizontal)
      #expect(result.allLeafIDs == [a, b])
    }

    @Test("inserts left of target leaf when placeNewRight is false")
    func insertLeft() {
      let tree = SplitNode.leaf(id: a)
      let result = tree.inserting(newID: b, at: a, direction: .horizontal, placeNewRight: false)
      #expect(result.allLeafIDs == [b, a])
    }

    @Test("does not modify tree when target not found")
    func targetNotFound() {
      let tree = SplitNode.leaf(id: a)
      let unknown = UUID()
      let result = tree.inserting(newID: b, at: unknown, direction: .horizontal)
      #expect(result.allLeafIDs == [a])
    }

    @Test("inserts into nested tree")
    func nestedInsert() {
      let c = UUID()
      let tree = SplitNode.leaf(id: a)
        .inserting(newID: b, at: a, direction: .horizontal)
      let result = tree.inserting(newID: c, at: b, direction: .vertical)
      #expect(result.allLeafIDs == [a, b, c])
    }
  }

  // MARK: - removing

  @Suite("removing")
  struct RemovingTests {
    let a = UUID()
    let b = UUID()
    let c = UUID()

    @Test("removing single leaf returns nil")
    func removeSingleLeaf() {
      let tree = SplitNode.leaf(id: a)
      #expect(tree.removing(a) == nil)
    }

    @Test("removing left child promotes right")
    func removeLeft() {
      let tree = SplitNode.split(.init(
        direction: .horizontal, ratio: 0.5,
        left: .leaf(id: a), right: .leaf(id: b)
      ))
      let result = tree.removing(a)
      #expect(result?.allLeafIDs == [b])
    }

    @Test("removing right child promotes left")
    func removeRight() {
      let tree = SplitNode.split(.init(
        direction: .horizontal, ratio: 0.5,
        left: .leaf(id: a), right: .leaf(id: b)
      ))
      let result = tree.removing(b)
      #expect(result?.allLeafIDs == [a])
    }

    @Test("removing from nested tree")
    func removeNested() {
      // A | (B | C)
      let inner = SplitNode.split(.init(
        direction: .horizontal, ratio: 0.5,
        left: .leaf(id: b), right: .leaf(id: c)
      ))
      let tree = SplitNode.split(.init(
        direction: .horizontal, ratio: 0.5,
        left: .leaf(id: a), right: inner
      ))
      let result = tree.removing(b)
      #expect(result?.allLeafIDs == [a, c])
    }

    @Test("removing unknown ID returns tree unchanged")
    func removeUnknown() {
      let tree = SplitNode.split(.init(
        direction: .horizontal, ratio: 0.5,
        left: .leaf(id: a), right: .leaf(id: b)
      ))
      let result = tree.removing(UUID())
      #expect(result?.allLeafIDs == [a, b])
    }
  }

  // MARK: - siblingLeafID

  @Suite("siblingLeafID")
  struct SiblingTests {
    let a = UUID()
    let b = UUID()
    let c = UUID()

    @Test("simple split: sibling of left is right")
    func simpleSplitLeft() {
      let tree = SplitNode.split(.init(
        direction: .horizontal, ratio: 0.5,
        left: .leaf(id: a), right: .leaf(id: b)
      ))
      #expect(tree.siblingLeafID(of: a) == b)
    }

    @Test("simple split: sibling of right is left")
    func simpleSplitRight() {
      let tree = SplitNode.split(.init(
        direction: .horizontal, ratio: 0.5,
        left: .leaf(id: a), right: .leaf(id: b)
      ))
      #expect(tree.siblingLeafID(of: b) == a)
    }

    @Test("nested: A / (B | C), sibling of B is C (not A)")
    func nestedSiblingInner() {
      let inner = SplitNode.split(.init(
        direction: .horizontal, ratio: 0.5,
        left: .leaf(id: b), right: .leaf(id: c)
      ))
      let tree = SplitNode.split(.init(
        direction: .vertical, ratio: 0.5,
        left: .leaf(id: a), right: inner
      ))
      #expect(tree.siblingLeafID(of: b) == c)
    }

    @Test("nested: A / (B | C), sibling of A is B (first of right subtree)")
    func nestedSiblingOuter() {
      let inner = SplitNode.split(.init(
        direction: .horizontal, ratio: 0.5,
        left: .leaf(id: b), right: .leaf(id: c)
      ))
      let tree = SplitNode.split(.init(
        direction: .vertical, ratio: 0.5,
        left: .leaf(id: a), right: inner
      ))
      #expect(tree.siblingLeafID(of: a) == b)
    }

    @Test("nested: (A | B) / C, sibling of C is B (last of left subtree)")
    func nestedSiblingOuterRight() {
      let inner = SplitNode.split(.init(
        direction: .horizontal, ratio: 0.5,
        left: .leaf(id: a), right: .leaf(id: b)
      ))
      let tree = SplitNode.split(.init(
        direction: .vertical, ratio: 0.5,
        left: inner, right: .leaf(id: c)
      ))
      #expect(tree.siblingLeafID(of: c) == b)
    }

    @Test("leaf node returns nil")
    func leafReturnsNil() {
      let tree = SplitNode.leaf(id: a)
      #expect(tree.siblingLeafID(of: a) == nil)
    }
  }

  // MARK: - navigation

  @Suite("nextLeaf / previousLeaf")
  struct NavigationTests {
    let a = UUID()
    let b = UUID()
    let c = UUID()

    @Test("nextLeaf wraps around")
    func nextWraps() {
      let tree = SplitNode.split(.init(
        direction: .horizontal, ratio: 0.5,
        left: .leaf(id: a), right: .leaf(id: b)
      ))
      #expect(tree.nextLeaf(after: a) == b)
      #expect(tree.nextLeaf(after: b) == a)
    }

    @Test("previousLeaf wraps around")
    func prevWraps() {
      let tree = SplitNode.split(.init(
        direction: .horizontal, ratio: 0.5,
        left: .leaf(id: a), right: .leaf(id: b)
      ))
      #expect(tree.previousLeaf(before: a) == b)
      #expect(tree.previousLeaf(before: b) == a)
    }

    @Test("navigation with three leaves")
    func threeLeaves() {
      let inner = SplitNode.split(.init(
        direction: .horizontal, ratio: 0.5,
        left: .leaf(id: b), right: .leaf(id: c)
      ))
      let tree = SplitNode.split(.init(
        direction: .vertical, ratio: 0.5,
        left: .leaf(id: a), right: inner
      ))
      #expect(tree.nextLeaf(after: a) == b)
      #expect(tree.nextLeaf(after: b) == c)
      #expect(tree.nextLeaf(after: c) == a)
      #expect(tree.previousLeaf(before: a) == c)
    }
  }

  // MARK: - contains

  @Test("contains finds leaf in nested tree")
  func containsNested() {
    let inner = SplitNode.split(.init(
      direction: .horizontal, ratio: 0.5,
      left: .leaf(id: b), right: .leaf(id: c)
    ))
    let tree = SplitNode.split(.init(
      direction: .vertical, ratio: 0.5,
      left: .leaf(id: a), right: inner
    ))
    #expect(tree.contains(a))
    #expect(tree.contains(b))
    #expect(tree.contains(c))
    #expect(!tree.contains(d))
  }

  // MARK: - boundary: unknown IDs

  @Suite("unknown ID handling")
  struct UnknownIDTests {
    let a = UUID()
    let b = UUID()
    let unknown = UUID()

    @Test("siblingLeafID returns nil for unknown ID")
    func siblingUnknown() {
      let tree = SplitNode.split(.init(
        direction: .horizontal, ratio: 0.5,
        left: .leaf(id: a), right: .leaf(id: b)
      ))
      #expect(tree.siblingLeafID(of: unknown) == nil)
    }

    @Test("nextLeaf returns nil for unknown ID")
    func nextUnknown() {
      let tree = SplitNode.split(.init(
        direction: .horizontal, ratio: 0.5,
        left: .leaf(id: a), right: .leaf(id: b)
      ))
      #expect(tree.nextLeaf(after: unknown) == nil)
    }

    @Test("previousLeaf returns nil for unknown ID")
    func prevUnknown() {
      let tree = SplitNode.split(.init(
        direction: .horizontal, ratio: 0.5,
        left: .leaf(id: a), right: .leaf(id: b)
      ))
      #expect(tree.previousLeaf(before: unknown) == nil)
    }

    @Test("updateRatio on leaf node is no-op")
    func updateRatioOnLeaf() {
      var tree = SplitNode.leaf(id: a)
      tree.updateRatio(0.7, forSplitWithLeftContaining: a)
      #expect(tree.allLeafIDs == [a])
    }

    @Test("updateRatio with unknown ID is no-op")
    func updateRatioUnknown() {
      var tree = SplitNode.split(.init(
        direction: .horizontal, ratio: 0.5,
        left: .leaf(id: a), right: .leaf(id: b)
      ))
      tree.updateRatio(0.7, forSplitWithLeftContaining: unknown)
      if case let .split(s) = tree {
        #expect(s.ratio == 0.5)
      }
    }
  }

  // MARK: - directionalLeaf

  @Suite("directionalLeaf")
  struct DirectionalLeafTests {
    let a = UUID()
    let b = UUID()
    let c = UUID()
    let d = UUID()

    @Test("horizontal split: left from right returns left leaf")
    func horizontalLeftFromRight() {
      let tree = SplitNode.split(.init(
        direction: .horizontal, ratio: 0.5,
        left: .leaf(id: a), right: .leaf(id: b)
      ))
      #expect(tree.directionalLeaf(from: b, direction: .left) == a)
    }

    @Test("horizontal split: right from left returns right leaf")
    func horizontalRightFromLeft() {
      let tree = SplitNode.split(.init(
        direction: .horizontal, ratio: 0.5,
        left: .leaf(id: a), right: .leaf(id: b)
      ))
      #expect(tree.directionalLeaf(from: a, direction: .right) == b)
    }

    @Test("horizontal split: left from left returns nil")
    func horizontalLeftFromLeft() {
      let tree = SplitNode.split(.init(
        direction: .horizontal, ratio: 0.5,
        left: .leaf(id: a), right: .leaf(id: b)
      ))
      #expect(tree.directionalLeaf(from: a, direction: .left) == nil)
    }

    @Test("horizontal split: up/down returns nil")
    func horizontalUpDown() {
      let tree = SplitNode.split(.init(
        direction: .horizontal, ratio: 0.5,
        left: .leaf(id: a), right: .leaf(id: b)
      ))
      #expect(tree.directionalLeaf(from: a, direction: .up) == nil)
      #expect(tree.directionalLeaf(from: a, direction: .down) == nil)
    }

    @Test("vertical split: up from bottom returns top leaf")
    func verticalUpFromBottom() {
      let tree = SplitNode.split(.init(
        direction: .vertical, ratio: 0.5,
        left: .leaf(id: a), right: .leaf(id: b)
      ))
      #expect(tree.directionalLeaf(from: b, direction: .up) == a)
    }

    @Test("vertical split: down from top returns bottom leaf")
    func verticalDownFromTop() {
      let tree = SplitNode.split(.init(
        direction: .vertical, ratio: 0.5,
        left: .leaf(id: a), right: .leaf(id: b)
      ))
      #expect(tree.directionalLeaf(from: a, direction: .down) == b)
    }

    @Test("mixed: A | (B / C), left from B or C returns A")
    func mixedLeftFromNestedRight() {
      let inner = SplitNode.split(.init(
        direction: .vertical, ratio: 0.5,
        left: .leaf(id: b), right: .leaf(id: c)
      ))
      let tree = SplitNode.split(.init(
        direction: .horizontal, ratio: 0.5,
        left: .leaf(id: a), right: inner
      ))
      #expect(tree.directionalLeaf(from: b, direction: .left) == a)
      #expect(tree.directionalLeaf(from: c, direction: .left) == a)
    }

    @Test("mixed: A | (B / C), right from A returns B (first of right subtree)")
    func mixedRightFromLeft() {
      let inner = SplitNode.split(.init(
        direction: .vertical, ratio: 0.5,
        left: .leaf(id: b), right: .leaf(id: c)
      ))
      let tree = SplitNode.split(.init(
        direction: .horizontal, ratio: 0.5,
        left: .leaf(id: a), right: inner
      ))
      #expect(tree.directionalLeaf(from: a, direction: .right) == b)
    }

    @Test("mixed: A | (B / C), up from C returns B, up from B returns nil")
    func mixedUpDown() {
      let inner = SplitNode.split(.init(
        direction: .vertical, ratio: 0.5,
        left: .leaf(id: b), right: .leaf(id: c)
      ))
      let tree = SplitNode.split(.init(
        direction: .horizontal, ratio: 0.5,
        left: .leaf(id: a), right: inner
      ))
      #expect(tree.directionalLeaf(from: c, direction: .up) == b)
      #expect(tree.directionalLeaf(from: b, direction: .down) == c)
      #expect(tree.directionalLeaf(from: b, direction: .up) == nil)
      #expect(tree.directionalLeaf(from: c, direction: .down) == nil)
    }

    @Test("grid: (A / B) | (C / D)")
    func gridNavigation() {
      let leftInner = SplitNode.split(.init(
        direction: .vertical, ratio: 0.5,
        left: .leaf(id: a), right: .leaf(id: b)
      ))
      let rightInner = SplitNode.split(.init(
        direction: .vertical, ratio: 0.5,
        left: .leaf(id: c), right: .leaf(id: d)
      ))
      let tree = SplitNode.split(.init(
        direction: .horizontal, ratio: 0.5,
        left: leftInner, right: rightInner
      ))
      // horizontal
      #expect(tree.directionalLeaf(from: a, direction: .right) == c)
      #expect(tree.directionalLeaf(from: c, direction: .left) == a)
      #expect(tree.directionalLeaf(from: b, direction: .right) == d)
      #expect(tree.directionalLeaf(from: d, direction: .left) == b)
      // vertical
      #expect(tree.directionalLeaf(from: a, direction: .down) == b)
      #expect(tree.directionalLeaf(from: b, direction: .up) == a)
      #expect(tree.directionalLeaf(from: c, direction: .down) == d)
      #expect(tree.directionalLeaf(from: d, direction: .up) == c)
      // boundary
      #expect(tree.directionalLeaf(from: a, direction: .left) == nil)
      #expect(tree.directionalLeaf(from: a, direction: .up) == nil)
      #expect(tree.directionalLeaf(from: d, direction: .right) == nil)
      #expect(tree.directionalLeaf(from: d, direction: .down) == nil)
    }

    @Test("single leaf returns nil for all directions")
    func singleLeaf() {
      let tree = SplitNode.leaf(id: a)
      #expect(tree.directionalLeaf(from: a, direction: .left) == nil)
      #expect(tree.directionalLeaf(from: a, direction: .right) == nil)
      #expect(tree.directionalLeaf(from: a, direction: .up) == nil)
      #expect(tree.directionalLeaf(from: a, direction: .down) == nil)
    }

    @Test("unknown ID returns nil")
    func unknownID() {
      let tree = SplitNode.split(.init(
        direction: .horizontal, ratio: 0.5,
        left: .leaf(id: a), right: .leaf(id: b)
      ))
      #expect(tree.directionalLeaf(from: UUID(), direction: .left) == nil)
    }
  }

  // MARK: - updateRatio

  @Test("updateRatio changes ratio of split containing target in left child")
  func updateRatio() {
    var tree = SplitNode.split(.init(
      direction: .horizontal, ratio: 0.5,
      left: .leaf(id: a), right: .leaf(id: b)
    ))
    tree.updateRatio(0.7, forSplitWithLeftContaining: a)
    if case let .split(s) = tree {
      #expect(s.ratio == 0.7)
    } else {
      Issue.record("Expected split node")
    }
  }

  @Test("updateRatio targets the split whose left child contains the ID")
  func updateRatioNested() {
    // (A | B) / C — updating with A targets the root (left contains A)
    let inner = SplitNode.split(.init(
      direction: .horizontal, ratio: 0.5,
      left: .leaf(id: a), right: .leaf(id: b)
    ))
    var tree = SplitNode.split(.init(
      direction: .vertical, ratio: 0.5,
      left: inner, right: .leaf(id: c)
    ))
    tree.updateRatio(0.3, forSplitWithLeftContaining: a)
    if case let .split(outer) = tree {
      #expect(outer.ratio == 0.3)
    } else {
      Issue.record("Expected split node")
    }
  }

  @Test("updateRatio does not affect sibling splits")
  func updateRatioSibling() {
    // A / (B | C) — updating with B targets the inner split
    let inner = SplitNode.split(.init(
      direction: .horizontal, ratio: 0.5,
      left: .leaf(id: b), right: .leaf(id: c)
    ))
    var tree = SplitNode.split(.init(
      direction: .vertical, ratio: 0.5,
      left: .leaf(id: a), right: inner
    ))
    tree.updateRatio(0.7, forSplitWithLeftContaining: b)
    if case let .split(outer) = tree {
      #expect(outer.ratio == 0.5)
      if case let .split(innerResult) = outer.right {
        #expect(innerResult.ratio == 0.7)
      } else {
        Issue.record("Expected inner split")
      }
    } else {
      Issue.record("Expected split node")
    }
  }

  // MARK: - Codable

  @Suite("Codable")
  struct CodableTests {
    let a = UUID()
    let b = UUID()
    let c = UUID()

    @Test("leaf round-trips through JSON")
    func leafRoundTrip() throws {
      let node = SplitNode.leaf(id: a)
      let data = try JSONEncoder().encode(node)
      let decoded = try JSONDecoder().decode(SplitNode.self, from: data)
      #expect(decoded.allLeafIDs == [a])
    }

    @Test("simple split round-trips through JSON")
    func splitRoundTrip() throws {
      let node = SplitNode.split(.init(
        direction: .horizontal, ratio: 0.6,
        left: .leaf(id: a), right: .leaf(id: b)
      ))
      let data = try JSONEncoder().encode(node)
      let decoded = try JSONDecoder().decode(SplitNode.self, from: data)
      #expect(decoded.allLeafIDs == [a, b])
      if case let .split(s) = decoded {
        #expect(s.direction == .horizontal)
        #expect(s.ratio == 0.6)
      } else {
        Issue.record("Expected split node")
      }
    }

    @Test("nested split tree round-trips through JSON")
    func nestedRoundTrip() throws {
      let inner = SplitNode.split(.init(
        direction: .vertical, ratio: 0.4,
        left: .leaf(id: b), right: .leaf(id: c)
      ))
      let node = SplitNode.split(.init(
        direction: .horizontal, ratio: 0.5,
        left: .leaf(id: a), right: inner
      ))
      let data = try JSONEncoder().encode(node)
      let decoded = try JSONDecoder().decode(SplitNode.self, from: data)
      #expect(decoded.allLeafIDs == [a, b, c])
    }

    @Test("dictionary with UUID keys round-trips")
    func dictionaryRoundTrip() throws {
      let sessionID = UUID()
      let dict: [UUID: SplitNode] = [
        sessionID: .split(.init(
          direction: .horizontal, ratio: 0.5,
          left: .leaf(id: a), right: .leaf(id: b)
        ))
      ]
      let data = try JSONEncoder().encode(dict)
      let decoded = try JSONDecoder().decode([UUID: SplitNode].self, from: data)
      #expect(decoded[sessionID]?.allLeafIDs == [a, b])
    }
  }
}
