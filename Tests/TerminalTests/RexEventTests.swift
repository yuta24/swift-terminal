import Foundation
@testable import TerminalSession
import Testing

private func json(_ text: String) throws -> JSONValue {
  try JSONValue.parse(Data(text.utf8))
}

@Suite("Rex control events")
struct RexEventTests {
  @Test func sessionEventIsUnwrapped() throws {
    let payload = try json("""
    {"type":"session_event","payload":{"session_id":"session:a",
     "event":{"type":"session_view_changed","payload":{"revision":7}}}}
    """)
    let event = try #require(RexControlEvent.parse(payload))
    guard case let .session(id, type, fields) = event else { Issue.record("\(event)")
      return
    }
    #expect(id == "session:a")
    #expect(type == "session_view_changed")
    #expect(fields["revision"]?.int == 7)
  }

  @Test func eventDroppedTopLevelAndInsideSession() throws {
    let top = try json("""
    {"type":"event_dropped","payload":{"event_type":"block_event","session_id":"session:a",
     "block_id":"block:b","block_event_name":"foo","size":2000000}}
    """)
    let expected = RexControlEvent.dropped(eventType: "block_event", sessionID: "session:a", blockID: "block:b")
    #expect(RexControlEvent.parse(top) == expected)
    let inner = try json("""
    {"type":"session_event","payload":{"session_id":"session:a",
     "event":{"type":"event_dropped","payload":{"event_type":"block_event","size":9}}}}
    """)
    #expect(RexControlEvent.parse(inner) == .dropped(eventType: "block_event", sessionID: "session:a", blockID: nil))
  }

  @Test func promptRequestedAndEnded() throws {
    let requested = try json("""
    {"type":"client_prompt_requested","payload":{"call_id":"call:1","action":"pick-file",
     "prompt":{"kind":"pick","title":"Open","items":[{"id":"a","title":"A","subtitle":"first"},{"title":"no id"}]},
     "timeout_ms":30000}}
    """)
    let event = try #require(RexControlEvent.parse(requested))
    guard case let .promptRequested(prompt) = event else { Issue.record("\(event)")
      return
    }
    #expect(prompt.callID == "call:1")
    #expect(prompt.kind == "pick")
    #expect(prompt.items == [RexPrompt.Item(id: "a", title: "A", subtitle: "first")])
    #expect(prompt.timeoutMilliseconds == 30000)

    let ended = try json(#"{"type":"client_prompt_ended","payload":{"call_id":"call:1","reason":"answered"}}"#)
    #expect(RexControlEvent.parse(ended) == .promptEnded(callID: "call:1", reason: "answered"))
  }

  @Test func unknownEventsPassThrough() throws {
    let event = try json(#"{"type":"session_created","payload":{"session_id":"session:z"}}"#)
    guard case let .server(type, fields) = try #require(RexControlEvent.parse(event)) else {
      Issue.record("not a server event")
      return
    }
    #expect(type == "session_created")
    #expect(fields["session_id"]?.string == "session:z")
    #expect(try RexControlEvent.parse(json(#"{"payload":{}}"#)) == nil)
  }

  @Test func sequencerFindsGapsAndStaleEvents() {
    var sequencer = RexEventSequencer()
    #expect(sequencer.accept(1) == .next)
    #expect(sequencer.accept(2) == .next)
    #expect(sequencer.accept(5) == .gap(expected: 3))
    #expect(sequencer.accept(4) == .stale)
    #expect(sequencer.accept(5) == .stale)
    #expect(sequencer.accept(6) == .next)
    sequencer.reset()
    #expect(sequencer.accept(1) == .next)
  }

  @Test func helloAsksForRevision24DownTo12() throws {
    let text = try RexControlClient.helloText(client: .init(), reconnectToken: nil)
    let hello = try json(text)
    #expect(hello["api_revision"]?.int == 24)
    #expect(hello["api_min_revision"]?.int == 12)
    #expect(hello["reconnect_token"] == nil)
    #expect(text.utf8.count < 512)

    var info = RexControlClient.ClientInfo()
    info.name = String(repeating: "n", count: 400)
    let resumed = try json(RexControlClient.helloText(client: info, reconnectToken: "token-x"))
    #expect(resumed["reconnect_token"]?.string == "token-x")
    #expect(resumed["client"]?["name"]?.string?.count == 64)
  }

  @Test func viewRefreshOnlyForNewerRevisions() {
    var state = RexViewRefreshState()
    #expect(state.request(revision: 3, held: 5) == false)
    #expect(state.request(revision: 6, held: 5) == true)
    #expect(state.request(revision: 7, held: 5) == false) // in flight: queued
    #expect(state.finished(fetched: 6) == true) // 7 was announced
    #expect(state.finished(fetched: 7) == false)
    #expect(state.request(revision: nil, held: 7) == true) // gap / event_dropped: always
    #expect(state.finished(fetched: nil) == false) // failed, nothing newer announced
  }
}

@Suite("Rex session view")
struct RexSessionViewTests {
  static let fixture = """
  {"revision":9,"session_id":"session:a","label":"work","active_window_id":"window:2",
   "windows":[
    {"window_id":"window:1","label":"one","focused_block_id":"block:x","layers":[
      {"layer_id":"layer:1","kind":"tiled","bounds":[0,0,1,1],"layout":null,"blocks":[
        {"block_id":"block:x","creator_name":"com.superlogical.terminal","label":"x"}]}]},
    {"window_id":"window:2","label":"two","focused_block_id":"block:f",
     "zoomed_block_id":"block:f","tiled_zoomed_block_id":"block:t","layers":[
      {"layer_id":"layer:2","kind":"tiled","bounds":[0,0,1,1],"layout":{"rect":[0,0,1,1],"block_id":"block:t"},
       "blocks":[{"block_id":"block:t","creator_name":"com.superlogical.terminal","owner":"client:me"}]},
      {"layer_id":"layer:3","kind":"floating","bounds":[0.1,0.1,0.5,0.5],"state":"minimized","layout":null,
       "blocks":[{"block_id":"block:f","creator_name":"com.superlogical.terminal"},
                 {"block_id":"block:w","creator_name":"com.example.web"}]}]}]}
  """

  @Test func parsesWindowsLayersAndZoom() throws {
    let view = try RexSessionView(json: json(Self.fixture))
    #expect(view.revision == 9)
    #expect(view.label == "work")
    #expect(view.windows.count == 2)
    let active = try #require(view.activeWindow)
    #expect(active.windowID == "window:2")
    #expect(active.zoomedBlockID == "block:f")
    #expect(active.tiledZoomedBlockID == "block:t")
    #expect(active.effectiveTiledZoomedBlockID == "block:t")
    #expect(active.layers[1].bounds == [0.1, 0.1, 0.5, 0.5])
    #expect(active.layers[1].state == "minimized")
    #expect(active.layers[0].layout != nil)
    #expect(view.windows[0].layers[0].layout == nil)
    #expect(view.block("block:t")?.owner == "client:me")
    #expect(view.terminalBlocks.map(\.blockID) == ["block:x", "block:t", "block:f"])
  }

  @Test func preferredTerminalBlock() throws {
    let view = try RexSessionView(json: json(Self.fixture))
    #expect(view.preferredTerminalBlock(id: "block:x")?.blockID == "block:x")
    #expect(view.preferredTerminalBlock(id: "block:w")?.blockID == "block:f") // not a terminal
    #expect(view.preferredTerminalBlock(id: nil)?.blockID == "block:f")
    #expect(RexSessionView(json: .object([:])).preferredTerminalBlock(id: nil) == nil)
  }

  @Test func olderRevisionsFallBackToZoomedBlock() throws {
    let tiled = try json("""
    {"window_id":"w","zoomed_block_id":"block:t","layers":[{"kind":"tiled","bounds":[0,0,1,1],
     "blocks":[{"block_id":"block:t"}]},{"kind":"floating","bounds":[0,0,1,1],"blocks":[{"block_id":"block:f"}]}]}
    """)
    let view = RexSessionView(json: .object(["windows": .array([tiled])]))
    #expect(view.windows[0].effectiveTiledZoomedBlockID == "block:t")

    var floating = view
    floating.windows[0].zoomedBlockID = "block:f"
    #expect(floating.windows[0].effectiveTiledZoomedBlockID == nil)
  }
}
