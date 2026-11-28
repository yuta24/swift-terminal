import Foundation

/// `session.view` (also the `view` of `session.attach` / `session.bootstrap`).
public struct RexSessionView: Sendable, Equatable {
  public struct Block: Sendable, Equatable {
    public var blockID: String
    public var label: String?
    public var creatorName: String?
    public var flavor: String?
    public var hostID: String?
    public var owner: String?
    public var isTerminal: Bool {
      creatorName == RexAPI.terminalCreator
    }
  }

  public struct Layer: Sendable, Equatable {
    public var layerID: String?
    public var kind: String
    public var bounds: [Double]
    public var state: String?
    public var blocks: [Block]
    /// The split tree, kept raw until a UI draws it.
    public var layout: JSONValue?
    public var isTiled: Bool {
      kind == "tiled"
    }
  }

  public struct Window: Sendable, Equatable {
    public var windowID: String?
    public var label: String?
    public var focusedBlockID: String?
    /// The focused block, if zoomed (tiled or floating).
    public var zoomedBlockID: String?
    /// The tiled layer's zoomed block (revision 24+).
    public var tiledZoomedBlockID: String?
    public var layers: [Layer]

    public var blocks: [Block] {
      layers.flatMap(\.blocks)
    }

    /// `tiled_zoomed_block_id`, or for servers translated below it, `zoomed_block_id` when that
    /// block sits in the tiled layer.
    public var effectiveTiledZoomedBlockID: String? {
      if let tiledZoomedBlockID { return tiledZoomedBlockID }
      guard let zoomedBlockID, let tiled = layers.first(where: \.isTiled),
            tiled.blocks.contains(where: { $0.blockID == zoomedBlockID }) else { return nil }
      return zoomedBlockID
    }
  }

  public var revision: Int
  public var sessionID: String?
  public var label: String?
  public var activeWindowID: String?
  public var windows: [Window]

  public init(json: JSONValue) {
    revision = json["revision"]?.int ?? 0
    sessionID = json["session_id"]?.string
    label = json["label"]?.string
    activeWindowID = json["active_window_id"]?.string
    windows = (json["windows"]?.array ?? []).map(Self.window)
  }

  public var activeWindow: Window? {
    windows.first { $0.windowID != nil && $0.windowID == activeWindowID } ?? windows.first
  }

  public var terminalBlocks: [Block] {
    windows.flatMap(\.blocks).filter(\.isTerminal)
  }

  public func block(_ id: String) -> Block? {
    windows.lazy.flatMap(\.blocks).first { $0.blockID == id }
  }

  /// The block with this ID if it is in the view and is not a terminal (nothing to stream).
  public func nonTerminalBlock(id: String?) -> Block? {
    guard let id, let block = block(id), !block.isTerminal else { return nil }
    return block
  }

  /// The requested terminal block, else the active window's focused terminal, else the first one.
  public func preferredTerminalBlock(id: String?, exact: Bool = false) -> Block? {
    let terminals = terminalBlocks
    if let id, let match = terminals.first(where: { $0.blockID == id }) { return match }
    if exact, id != nil { return nil }
    if let focused = activeWindow?.focusedBlockID, let match = terminals.first(where: { $0.blockID == focused }) {
      return match
    }
    return terminals.first
  }

  private static func window(_ json: JSONValue) -> Window {
    Window(
      windowID: json["window_id"]?.string,
      label: json["label"]?.string,
      focusedBlockID: json["focused_block_id"]?.string,
      zoomedBlockID: json["zoomed_block_id"]?.string,
      tiledZoomedBlockID: json["tiled_zoomed_block_id"]?.string,
      layers: (json["layers"]?.array ?? []).map(layer)
    )
  }

  private static func layer(_ json: JSONValue) -> Layer {
    Layer(
      layerID: json["layer_id"]?.string,
      kind: json["kind"]?.string ?? "floating",
      bounds: (json["bounds"]?.array ?? []).compactMap(\.double),
      state: json["state"]?.string,
      blocks: (json["blocks"]?.array ?? []).compactMap(block),
      layout: json["layout"].flatMap { $0 == .null ? nil : $0 }
    )
  }

  private static func block(_ json: JSONValue) -> Block? {
    guard let id = json["block_id"]?.string else { return nil }
    return Block(
      blockID: id,
      label: json["label"]?.string,
      creatorName: json["creator_name"]?.string,
      flavor: json["flavor"]?.string,
      hostID: json["host_id"]?.string,
      owner: json["owner"]?.string
    )
  }
}
