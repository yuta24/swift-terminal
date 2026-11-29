import Foundation
import Terminal
import TerminalSession
import Testing

extension ModHostTests {
  @Test func closingOverlayKeepsThePaneSelectedByAnAppCommand() async throws {
    let model = WindowModel()
    let host = makeHost(for: model)
    defer { host.close() }
    let tab = try #require(model.selectedSessionID)
    model.runModCommand(.splitPane, args: ["direction": "right"])
    let original = model.focusedLeaf(for: tab)
    try await host.apply(snapshot(Self.simpleOverlay))
    try #require(await eventually { host.overlay != nil })

    model.runModCommand(.focusPane, args: ["direction": "left"])
    let selected = model.focusedLeaf(for: tab)
    try #require(selected != original)
    var restored: ModHost.Pane?
    host.restoreTerminalFocus = { restored = $0 }
    try host.dismissOverlay(#require(host.overlay?.content.id))

    #expect(model.focusedLeaf(for: tab) == selected)
    #expect(restored == .init(tab: tab, leaf: selected))
  }

  @Test func closingOverlayKeepsServerFocusWithoutSendingARexFocusRequest() async throws {
    let model = WindowModel()
    let remote = RemoteFocusRecorder()
    model.remoteHandler = remote
    let view = try RexSessionView(json: JSONValue.parse(Data("""
    {"active_window_id":"window:test","windows":[
      {"window_id":"window:test","focused_block_id":"block:left","layers":[
        {"kind":"tiled","layout":{"split":{
          "direction":"horizontal","before":{"block_id":"block:left"},"after":{"block_id":"block:right"}
        }}}
      ]}
    ]}
    """.utf8)))
    var layout = try #require(RexWindowLayout.make(from: view))
    let tab = model.addRemoteSession(.init(sessionID: "session:test", label: "Test"), layout: layout).id
    let original = RexLeafID.leaf(forBlock: "block:left")
    let selected = RexLeafID.leaf(forBlock: "block:right")
    #expect(model.focusedLeaf(for: tab) == original)
    let host = makeHost(for: model)
    defer { host.close() }
    try await host.apply(snapshot(Self.simpleOverlay))
    try #require(await eventually { host.overlay != nil })

    layout.focusedLeaf = selected
    model.applyRemoteLayout(layout, for: tab)
    try #require(model.focusedLeaf(for: tab) == selected)
    var restored: ModHost.Pane?
    host.restoreTerminalFocus = { restored = $0 }
    try host.dismissOverlay(#require(host.overlay?.content.id))

    #expect(model.focusedLeaf(for: tab) == selected)
    #expect(restored == .init(tab: tab, leaf: selected))
    #expect(remote.focusRequests.isEmpty)
  }

  private static let simpleOverlay =
    #"st.overlay.open(() => st.text("Overlay"), { width: 200, height: 100 });"#

  private final class RemoteFocusRecorder: RemoteTabHandling {
    private(set) var focusRequests: [UUID] = []

    func remoteFocus(tab: UUID, leaf: UUID) {
      focusRequests.append(leaf)
    }

    func remoteSplit(tab: UUID, leaf: UUID, direction: SplitNode.Direction, placeNewAfter: Bool) {}
    func remoteMoveFocus(tab: UUID, from leaf: UUID, move: RemoteFocusMove) {}
    func remoteClose(tab: UUID, leaf: UUID) {}
    func remoteUndoClose(tab: UUID) {}
    func remoteToggleZoom(tab: UUID, leaf: UUID) {}
    func remoteSetRatio(tab: UUID, split: SplitNode.Split, ratio: CGFloat) {}
    func remoteTabClosed(_ tab: UUID) {}
  }
}
