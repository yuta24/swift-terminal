import Foundation
import TerminalSession

/// The few facts of a window layout the probe checks (the app converts it with `RexWindowLayout`,
/// which lives in the UI module the probe does not link).
struct ProbeLayout: Equatable {
  var leaves: [String]
  var rootRatio: Double?
  var zoomed: String?
  var focused: String?

  init?(_ view: RexSessionView) {
    guard let window = view.activeWindow, let layer = window.layers.first(where: \.isTiled),
          let layout = layer.layout else { return nil }
    leaves = Self.leaves(layout)
    rootRatio = layout["split"]?["ratio"]?.double
    zoomed = window.effectiveTiledZoomedBlockID
    focused = window.focusedBlockID
  }

  private static func leaves(_ node: JSONValue) -> [String] {
    if let id = node["block_id"]?.string { return [id] }
    guard let split = node["split"] else { return [] }
    return [split["before"], split["after"]].compactMap(\.self).flatMap { leaves($0) }
  }
}

extension RexProbe {
  /// Split, drag a divider, zoom, focus and close on the probe's own temporary session, with two
  /// panes sharing one control connection.
  static func layoutTest(socket: String, sessionID: String) async throws {
    let link = RexSessionLink(socketPath: socket, sessionID: sessionID, clientName: "swift-terminal-probe")
    link.retain()
    var panes = [RexRemoteSession]()
    defer {
      for pane in panes {
        pane.close()
      }
      link.release()
    }
    func layout(_ name: String, _ predicate: (ProbeLayout) -> Bool) async throws -> ProbeLayout {
      let deadline = Date().addingTimeInterval(10)
      repeat {
        if let view = link.view, let layout = ProbeLayout(view), predicate(layout) {
          print("ok: \(name)")
          return layout
        }
        try await Task.sleep(for: .milliseconds(50))
      } while Date() < deadline
      print("LAYOUT TEST FAILED: \(name)")
      throw RexError.protocolViolation("layout test: \(name)")
    }
    let view = try await link.connect()
    guard let first = view.terminalBlocks.first?.blockID,
          let second = try await link.split(block: first, direction: .horizontal, side: .after)
    else { throw RexError.protocolViolation("layout test: split") }
    _ = try await layout("split right gives two panes") { $0.leaves == [first, second] }
    for block in [first, second] {
      let target = RexTarget(sessionID: sessionID, blockID: block, exactBlock: true)
      let pane = RexRemoteSession(
        socketPath: socket, target: target, clientName: "swift-terminal-probe", ownership: .request, link: link
      )
      _ = try await pane.connect()
      panes.append(pane)
    }
    panes[1].send(Data("echo pane-$((8*8))\r".utf8))
    guard await panes[1].waitForFrame(timeout: 10, where: { $0.plainText.contains("pane-64") }) != nil else {
      throw RexError.protocolViolation("layout test: second pane output")
    }
    print("ok: second pane has its own data stream")
    try await link.resizePane(direction: .horizontal, before: first, after: second, ratio: 0.25)
    _ = try await layout("divider ratio 0.25 comes back") { abs(($0.rootRatio ?? 0) - 0.25) < 0.001 }
    _ = try await link.zoom(block: second)
    _ = try await layout("zoom") { $0.zoomed == second && $0.leaves == [first, second] }
    _ = try await link.zoom(block: second)
    _ = try await layout("unzoom") { $0.zoomed == nil }
    try await link.focus(block: first)
    _ = try await layout("focus first") { $0.focused == first }
    try await link.close(block: second)
    _ = try await layout("close second collapses to one pane") { $0.leaves == [first] }
    print("LAYOUT TEST PASSED; link counters: \(link.diagnostics())")
  }
}
