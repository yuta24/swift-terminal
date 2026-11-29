# Rex as a remote backend

swift-terminal can show a pane of a [Rex](https://www.superlogical.com/rex) terminal server in its own
Ghostty-based renderer. This directory holds the reference material and recon notes behind the
`RexRemoteSession` proof of concept (`Sources/TerminalSession/Remote/`).

## API description

The Rex server describes its own API at `GET /llms.txt` over its local socket. That document is not
redistributed in this repository. Fetch it from your own server and save it here as
`llms-rev<N>.txt` (ignored by git). The notes below were written against revision 24
(Rex 0.1.0-preview.25), with revisions 14 (preview.19) and 12 (preview.14) for comparison.

The client sends `api_revision: 24, api_min_revision: 12` (`RexAPI.revision` and
`RexAPI.minimumRevision`). The server picks the newest revision both sides support, and newer servers
translate to and from revision 24's shapes. To receive the shapes of a newer `llms-rev<N>.txt`, a
client would send that N.

## Recon (Mac mini, 2026-11-28, after a second Sparkle update to build 2181)

| Item | Value |
| --- | --- |
| App | `/Applications/Rex Beta.app` 0.1.0, Sparkle build **2181** (preview.25, Rex.app commit `7619921e869f`). Matches the official preview-arm64 feed's latest item. Last Sparkle check: 2026-11-28 11:59 JST. |
| Server binary | `~/Library/Application Support/com.superlogical.rex/RexServer/Versions/Current/Rex Server.app/Contents/MacOS/rex` (also `Versions/2181`; same binary; not on `PATH`) |
| Version | `rex 0.1.0-preview.25`, commit `b070aae645f5`, built 2026-11-26 06:59 JST, API revision 24 (supports 0 to 24). Process started 2026-11-28 12:00 JST. |
| Listener | `--listen unix://~/Library/Application%20Support/rex/server.sock` as the primary endpoint. Reached with `rex -S unix://<socket>`. Peer-credential auth (`uid 501`). Settings were not changed. |
| Embedded libghostty | `go.mitchellh.com/libghostty v0.0.0-20261123035439-5bbe1d0d0990` -> Ghostty `74d1983f27eb` (23 Nov 2026). This is newer than the preview.14/19 pin (`5813c9461d5a`). |

Earlier the same day the running server was `0.1.0-preview.19` (commit `ad5a836cb95b`, API 14, app build 1973).

## Compatibility with libghostty-vt 1.0.2

Ghostty `74d1983f` is an ancestor of `vt-1.0.2` (compare: ahead 40, behind 0). The only snapshot-source
changes between them are on the decode side in `src/terminal/snapshot/{screen,snapshot}.zig`: 1.0.2
keeps a pending wrap at any column (not only the last). The encoder and the record layout did not
change (the 1.0.2 notes also say "snapshot format unchanged"). The earlier "restored page keeps spare
row capacity" fix is already in this pin. Verdict: **compatible**. 1.0.2 can decode preview.25
snapshots, and is slightly stricter/better about pending wraps than the server's Ghostty. Re-verified
after the update with `REX_INTEGRATION=1` and `RexProbe --type-test`.

The snapshot byte format is **not** covered by libghostty-vt's ABI promise, so re-check after a Rex
update: read the pin with
`python3 -c "import re,sys;print(re.search(rb'go.mitchellh.com/libghostty\t(\S+)',open(sys.argv[1],'rb').read()).group(1).decode())" <rex binary>`,
then `GIT_TAG` in go-libghostty's `CMakeLists.txt` at that commit.

## API revision 14 → 24 (what affects the PoC)

The control and data handshakes, `data.connect`, `client.key`, and the terminal stream (Ghostty
snapshot, then PTY bytes with rex1 APC messages of the form ESC _ rex1;<nonce>;<json> ESC backslash)
are unchanged. There are no new `rex1` APC types.

What did change:

- Docs and examples now say to send `api_revision: 24` to get revision-24 shapes. A client that
  still sends 12 is translated by the server (verified with this PoC after the restart).
- Hello `client.name` and `client.version` are truncated to 256 bytes. The PoC's values are short.
- Oversized events: at revision 24 the server sends `event_dropped` with the same `seq` and keeps
  the connection open. **A connection at a revision without `event_dropped` (including 12, which the PoC sent at first)
  gets nothing in its place**, so `seq` can skip. The client now sends 24 and also treats a gap as a resync.
- New events that an unattached connection can also receive: `client_prompt_requested` and
  `client_prompt_ended` (Lua `rex.ui` prompts). Answer with `client.reply`. The PoC ignores unknown
  events and does not show prompts.
- `session.view` / attach / bootstrap windows gained `tiled_zoomed_block_id`, and `zoomed_block_id`
  now means the focused zoomed block (tiled or floating). Relevant once a UI draws the layout.
- `session.bootstrap` may leave `selected_session` null when no session could be attached, not only
  when `attach_session_ids` was sent.
- New methods unused by the PoC: `client.undo_close`, `focus_history.reverse`,
  `session.transfer_window`, `com.superlogical.fs.{download,upload}_begin`,
  `com.superlogical.terminal.ports`, `com.superlogical.terminal.program_resume_records`. Several of
  these join the ordered-request line with `client.key`.

## What the client does (API revision 24, minimum 12)

1. Control WebSocket `/api/control` (`rex.control.v1`) over the Unix socket. Hello sends
   `api_revision: 24, api_min_revision: 12`, so an older server negotiates down (a client pinned to
   12 is covered by the live test). Then `session.list`, `session.attach`, `data.connect`.
2. Data WebSocket `/api/data` (`rex.data.terminal.v1`): binary HELLO (ticket) -> WELCOME (nonce).
3. The stream is a Ghostty snapshot, then raw PTY bytes. The snapshot goes through
   `ghostty_snapshot_decoder_new/ready/next` on a blocking reader (`RexByteQueue`); the decoder's
   `SOURCE_OFFSET` says where the live bytes start.
4. Live bytes pass through `RexStreamFilter`, which extracts rex1 APC messages (`resize`, `theme`,
   `child_exited`), drops look-alikes with another nonce, and forwards every other escape sequence.
5. Events (`RexControlEvent`): `session_event` is unwrapped; `RexEventSequencer` reports `seq` gaps;
   `event_dropped`, a gap, or a newer `session_view_changed` revision triggers `session.view`
   (`RexSessionView`, including `tiled_zoomed_block_id` with a fallback for older revisions).
   `client_prompt_requested` is answered `not_supported` until there is UI; `block_closed` and
   `session_destroyed` are reported.
6. `RexRemoteSession` conforms to `TerminalSessionProtocol`. The local `VTScreen` mirrors the server's
   terminal. Scrollback, selection, copy, and search run locally. Keys, paste (bracketed when the
   program asks), mouse, and focus are encoded by the mirror, which has the same modes, and sent
   with `com.superlogical.terminal.write`. The mirror's replies to queries (DSR, DA) are dropped,
   because the server's terminal answers them. Writes are ordered with one in flight. They are
   chunked under `limits.max_message_bytes`, with JSON escaping counted and no scalar split. The
   write method takes a string, so bytes that are not valid UTF-8 (legacy X10 mouse past column
   95) are dropped and counted.
7. Ownership (`RexOwnership`): `observe` (default: never claims, never sends a size), `request`, or
   `take` via `session.own_block`. As owner, the session sends `com.superlogical.terminal.resize`.
   The grid always follows rex1 `resize`, while this view's cell size is kept for pixel math.
   `close()` disowns the block and leaves the Rex session running.
8. Reconnect. The control connection uses the newest `reconnect_token`. A failed attempt keeps the
   previous one. If `resumed` is false, the session attaches again and claims again. Then
   `session.view` is re-read. The data connection uses RESUME with the exact count of stream bytes
   handed on (`RexDataStreamState`, fixture-tested). WELCOMEs are not counted, the count carries
   across connections, and the latest token is used. A write whose answer was lost with the
   connection is abandoned, never resent. A write that was certainly not sent (`notSent`) is
   queued again. Attempts back off 0.5, 1, 2, 4, 8, 8, and 8 s, inside the server's 60 s hold.

The WebSocket client is hand-written (`WebSocketFraming.swift`, `RexWebSocket.swift`) because
URLSession has no Unix sockets and Network.framework's WebSocket protocol cannot set a request path on
a Unix endpoint.

## In the app

File > Open Rex Session… (Shift-Cmd-O) lists `session.list` in a small alert and opens the chosen
session in a new tab. The tab shows every pane of the session's active window: the server's tiled
layout tree (`session.view` → window → first tiled layer → `layout`) is converted by `RexWindowLayout`
into the app's `SplitNode` (leaf id = the block's UUID, ratio clamped to 0.02…0.98).

- One control connection per session (`RexSessionLink`, shared through `RexLinkRegistry`); each pane is
  a `RexRemoteSession` that adds only its own data stream. Ownership stays `request`.
- The app never changes a Rex layout locally. Split right/down, close pane, focus (by pane, direction,
  next/previous) and divider drags are sent to the server (`session.new_split`, `block.close`,
  `session.focus_block` / `focus_direction` / `focus_next_pane`, `session.resize_pane`), and the tab
  redraws from the `session_view_changed` → `session.view` it gets back. Coalesced: one ratio request
  in flight per tab.
- Zoom: Window > Toggle Pane Zoom (Rex) (Shift-Cmd-Return) calls `session.zoom_block`. A zoomed tab
  draws only the zoomed pane; the tree is unchanged.
- Focus follows the server's `focused_block_id`; clicking a pane focuses it on the server.
- Rex tabs are stored in the session snapshot and re-attach at launch ("restore session"). If the
  session is gone (`session_not_found`/404 on attach, `session_destroyed`, or no tiled layout left) the
  tab closes silently.

Limits: floating layers are not drawn (`floatingBlockCount` is recorded); only the active window of a
session is shown; a non-terminal block shows a "terminal block not found" error pane; a new split has no
cwd inheritance; moving a Rex tab to another window re-applies the layout but is lightly tested.

## Trying it

```sh
xcrun swift run RexProbe --list                  # sessions on the local server
xcrun swift run RexProbe --session <label|id>    # attach read-only (observe), print the screen
xcrun swift run RexProbe --type-test             # throwaway session, destroyed at the end:
                                                 # client.key typing; then as owner (take): resize,
                                                 # send, paste, 300000-byte chunked write, search,
                                                 # and a drop of both connections (resume, no double write); then a layout phase:
                                                 # split, shared link, divider, zoom, focus, close
REX_INTEGRATION=1 ./scripts/test.sh RexLiveServerTests   # opt-in live tests (the layout test uses its own temporary session)
```

Attaching registers swift-terminal as a client of the session (Rex shows it in `client.list`). Nothing
logs reconnect tokens or data tickets.

## Not done yet

- After a control reconnect that comes back as a new client (more than 60 s away), the old data
  stream ends. Restarting it needs a new ticket and a new snapshot in a fresh mirror. For now the
  pane reports the error.
- Close codes 1013 (`data reconnect required`) and REJECT on RESUME are not restarted either; they
  are reported.
- Layout: floating layers and windows other than the active one are not drawn.
- Prompts are declined (`not_supported`); there is no UI for them.
- Selection autoscroll ticks (the local session's 16 ms timer) are not driven for Rex panes.
- Remote transports: `--extra-listen` HTTP, SSH, Tailscale (needs Yu's decision on enabling a listener).
