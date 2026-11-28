import Foundation
@testable import Terminal
@testable import TerminalSession
import Testing

/// Opt-in (REX_INTEGRATION=1): splits, resizes, zooms, focuses and closes panes on a temporary
/// session of its own and destroys it afterwards. User sessions are never touched.
@Suite("Live Rex layout (opt-in)", .serialized)
struct RexLayoutLiveTests {
  static let enabled = ProcessInfo.processInfo.environment["REX_INTEGRATION"] == "1"

  /// Polls the link's view until `predicate` gives a layout.
  static func wait(
    _ link: RexSessionLink, timeout: TimeInterval = 10, _ predicate: (RexWindowLayout) -> Bool
  ) async -> RexWindowLayout? {
    let deadline = Date().addingTimeInterval(timeout)
    repeat {
      if let view = link.view, let layout = RexWindowLayout.make(from: view), predicate(layout) { return layout }
      try? await Task.sleep(for: .milliseconds(50))
    } while Date() < deadline
    return nil
  }

  @Test(.enabled(if: enabled))
  func splitResizeZoomFocusAndClose() async throws {
    let socket = ProcessInfo.processInfo.environment["REX_SOCKET"] ?? RexAPI.defaultSocketPath
    let creator = try await RexControlClient.connect(socketPath: socket)
    let created = try await creator.call("session.create", .object([
      "label": .string("swift-terminal-layout-test"),
      "initial_windows": .array([.object([
        "window_label": .string("layout"),
        "layout": .object(["block": .object(["flavor": .string("com.superlogical.terminal.shell")])])
      ])])
    ]))
    let sessionID = try #require(created["session_id"]?.string)
    let link = RexSessionLink(socketPath: socket, sessionID: sessionID, clientName: "swift-terminal-tests")
    link.retain()
    var panes = [RexRemoteSession]()
    do {
      try await scenario(link: link, socket: socket, sessionID: sessionID, panes: &panes)
    } catch {
      await cleanUp(creator: creator, link: link, panes: panes, sessionID: sessionID)
      throw error
    }
    await cleanUp(creator: creator, link: link, panes: panes, sessionID: sessionID)
  }

  private func cleanUp(creator: RexControlClient, link: RexSessionLink, panes: [RexRemoteSession],
                       sessionID: String) async {
    for pane in panes {
      pane.close()
    }
    link.release()
    // Only this test's own session: attach (destroy needs it), then destroy.
    _ = try? await creator.call("session.attach", .object(["session_id": .string(sessionID)]))
    _ = try? await creator.call("session.destroy", .object(["session_id": .string(sessionID)]))
    await creator.close()
  }

  // swiftlint:disable:next function_body_length
  private func scenario(link: RexSessionLink, socket: String, sessionID: String,
                        panes: inout [RexRemoteSession]) async throws {
    // The picker reads the layout over its own short-lived connection.
    let preview = try await RexSessionBrowser.layout(sessionID: sessionID, socketPath: socket)
    #expect(preview?.leaves.count == 1)
    let first = try #require(try await link.connect().terminalBlocks.first?.blockID)
    var layout = try #require(await Self.wait(link) { $0.leaves.count == 1 })
    #expect(layout.blockIDs.values.contains(first))

    // Split right: before = the original, after = the new block, which takes focus.
    let second = try #require(try await link.split(block: first, direction: .horizontal, side: .after))
    layout = try #require(await Self.wait(link) { $0.leaves.count == 2 })
    guard case let .split(outer) = layout.tree else {
      Issue.record("not a split")
      return
    }
    #expect(outer.direction == .horizontal && outer.ratio == 0.5)
    #expect(layout.leaves == [RexLeafID.leaf(forBlock: first), RexLeafID.leaf(forBlock: second)])
    #expect(layout.focusedLeaf == RexLeafID.leaf(forBlock: second))

    // Two panes share the link and each has its own data stream.
    for block in [first, second] {
      let pane = RexRemoteSession(
        socketPath: socket, target: RexTarget(sessionID: sessionID, blockID: block, exactBlock: true),
        clientName: "swift-terminal-tests", ownership: .request, link: link
      )
      _ = try await pane.connect()
      panes.append(pane)
    }
    panes[0].send(Data("echo pane-one-$((6*7))\r".utf8))
    panes[1].send(Data("echo pane-two-$((5*5))\r".utf8))
    #expect(await panes[0].waitForFrame(timeout: 10) { $0.plainText.contains("pane-one-42") } != nil)
    #expect(await panes[1].waitForFrame(timeout: 10) { $0.plainText.contains("pane-two-25") } != nil)
    #expect(panes[0].currentFrame()?.plainText.contains("pane-two-25") == false)

    // Split the second one down: a nested layout.
    let third = try #require(try await link.split(block: second, direction: .vertical, side: .after))
    layout = try #require(await Self.wait(link) { $0.leaves.count == 3 })
    guard case let .split(root) = layout.tree, case let .split(inner) = root.right else {
      Issue.record("not nested")
      return
    }
    #expect(inner.direction == .vertical)
    #expect(layout.leaves.last == RexLeafID.leaf(forBlock: third))

    // Divider: ratio goes to the server and comes back in the view.
    try await link.resizePane(direction: .horizontal, before: first, after: second, ratio: 0.3)
    layout = try #require(await Self.wait(link) {
      if case let .split(split) = $0.tree { abs(split.ratio - 0.3) < 0.001 } else { false }
    })
    #expect(layout.leaves.count == 3)

    // Zoom keeps the layout and names the zoomed leaf; a second call restores it.
    let before = layout.tree
    #expect(try await link.zoom(block: second))
    layout = try #require(await Self.wait(link) { $0.zoomedLeaf != nil })
    #expect(layout.zoomedLeaf == RexLeafID.leaf(forBlock: second))
    #expect(layout.tree == before)
    #expect(try await link.zoom(block: second) == false)
    layout = try #require(await Self.wait(link) { $0.zoomedLeaf == nil })

    // Focus: by block, then by direction.
    try await link.focus(block: first)
    layout = try #require(await Self.wait(link) { $0.focusedLeaf == RexLeafID.leaf(forBlock: first) })
    try await link.focus(direction: .right)
    layout = try #require(await Self.wait(link) { $0.focusedLeaf != RexLeafID.leaf(forBlock: first) })
    #expect(layout.focusedLeaf.map { layout.leaves.contains($0) } == true)

    // An undoable close: the pane leaves the view at once and comes back where it was.
    let beforeUndo = layout.tree
    try await link.close(block: third, undoable: true)
    layout = try #require(await Self.wait(link) { $0.leaves.count == 2 })
    #expect(try await link.undoClose() == third)
    layout = try #require(await Self.wait(link) { $0.leaves.count == 3 })
    #expect(layout.tree == beforeUndo)
    #expect(layout.focusedLeaf == RexLeafID.leaf(forBlock: third))
    #expect(try await link.undoClose() == nil)

    // Close the third, then the second: the layout collapses back to one pane.
    try await link.close(block: third)
    layout = try #require(await Self.wait(link) { $0.leaves.count == 2 })
    try await link.close(block: second)
    layout = try #require(await Self.wait(link) { $0.leaves.count == 1 })
    #expect(layout.leaves == [RexLeafID.leaf(forBlock: first)])

    // Closing the last block closes the window: nothing left to draw.
    try await link.close(block: first)
    let gone = await Self.wait(link, timeout: 5) { _ in false }
    #expect(gone == nil)
    let finalView = try #require(link.view)
    #expect(RexWindowLayout.make(from: finalView) == nil)
  }

  /// A new split starts in the source pane's directory; a directory the server refuses falls back.
  @Test(.enabled(if: enabled))
  func splitInheritsTheWorkingDirectory() async throws {
    let socket = ProcessInfo.processInfo.environment["REX_SOCKET"] ?? RexAPI.defaultSocketPath
    let creator = try await RexControlClient.connect(socketPath: socket)
    let created = try await creator.call("session.create", .object([
      "label": .string("swift-terminal-cwd-test"),
      "initial_windows": .array([.object([
        "window_label": .string("cwd"),
        "layout": .object(["block": .object(["flavor": .string(RexAPI.shellFlavor)])])
      ])])
    ]))
    let sessionID = try #require(created["session_id"]?.string)
    let link = RexSessionLink(socketPath: socket, sessionID: sessionID, clientName: "swift-terminal-tests")
    link.retain()
    var panes = [RexRemoteSession]()
    do {
      let first = try #require(try await link.connect().terminalBlocks.first?.blockID)
      let source = RexRemoteSession(
        socketPath: socket, target: RexTarget(sessionID: sessionID, blockID: first, exactBlock: true),
        clientName: "swift-terminal-tests", ownership: .request, link: link
      )
      _ = try await source.connect()
      panes.append(source)
      try await Task.sleep(for: .seconds(1))
      source.send(Data("cd /usr/share && echo moved-$((2*21))\r".utf8))
      #expect(await source.waitForFrame(timeout: 10) { $0.plainText.contains("moved-42") } != nil)
      // The next prompt reports the directory (OSC 7) when the shell does.
      try await Task.sleep(for: .milliseconds(500))
      #expect(await link.workingDirectory(block: first) == "/usr/share")

      let second = try #require(try await link.splitInheritingDirectory(block: first, direction: .horizontal,
                                                                        side: .after))
      _ = try #require(await Self.wait(link) { $0.leaves.count == 2 })
      let pane = RexRemoteSession(
        socketPath: socket, target: RexTarget(sessionID: sessionID, blockID: second, exactBlock: true),
        clientName: "swift-terminal-tests", ownership: .request, link: link
      )
      _ = try await pane.connect()
      panes.append(pane)
      try await Task.sleep(for: .seconds(1))
      pane.send(Data("echo \"in-$(pwd)\"\r".utf8))
      #expect(await pane.waitForFrame(timeout: 10) { $0.plainText.contains("in-/usr/share") } != nil)

      await Self.splitWithMissingDirectory(link, beside: second)
    } catch {
      await cleanUp(creator: creator, link: link, panes: panes, sessionID: sessionID)
      throw error
    }
    await cleanUp(creator: creator, link: link, panes: panes, sessionID: sessionID)
  }

  /// A directory that does not exist: the server's answer decides; the app falls back without one.
  static func splitWithMissingDirectory(_ link: RexSessionLink, beside block: String) async {
    do {
      let created = try await link.split(block: block, direction: .vertical, side: .after,
                                         cwd: "/nonexistent-swift-terminal-test")
      print("split with a missing cwd gave block: \(created != nil)")
    } catch {
      print("split with a missing cwd: \(error)")
    }
  }

  /// A session that does not exist is reported as such (the app closes a restored tab for it).
  @Test(.enabled(if: enabled))
  func missingSessionIsReportedAsGone() async throws {
    let link = RexSessionLink(
      socketPath: ProcessInfo.processInfo.environment["REX_SOCKET"] ?? RexAPI.defaultSocketPath,
      sessionID: "session:00000000-0000-4000-8000-000000000000", clientName: "swift-terminal-tests"
    )
    do {
      try await link.connect()
      Issue.record("attached to a session that cannot exist")
    } catch {
      let description = String(describing: error)
      #expect(Self.isGone(error), "\(description)")
    }
  }

  static func isGone(_ error: Error) -> Bool {
    guard case let RexError.remote(code, status, _) = error else { return false }
    return code == "session_not_found" || status == 404
  }
}
