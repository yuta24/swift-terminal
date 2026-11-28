# Rex as a remote backend

swift-terminal can show a pane of a [Rex](https://www.superlogical.com/rex) terminal server in its own
Ghostty-based renderer. This directory holds the reference material and recon notes behind the
`RexRemoteSession` proof of concept (`Sources/TerminalSession/Remote/`).

## Files

- `llms-rev12.txt`: the server's own API description, fetched on 2026-11-28 from `GET /llms.txt` over
  the local socket of Rex 0.1.0-preview.14 (API revision 12). Unmodified. Newer servers describe a
  newer revision, but translate to the revision a client asks for, so this client sends
  `api_revision: 12, api_min_revision: 12`.

## Recon (Mac mini, 2026-11-28)

| Item | Value |
| --- | --- |
| App | `/Applications/Rex Beta.app` 0.1.0 |
| Server binary | `~/Library/Application Support/com.superlogical.rex/RexServer/Versions/Current/Rex Server.app/Contents/MacOS/rex` (also the CLI; not on `PATH`) |
| Version | `rex 0.1.0-preview.14`, commit `7e460d02f515`, built 2026-11-09, API revision 12 (supports 0 to 12) |
| Listener | `--listen unix://~/Library/Application%20Support/rex/server.sock` only. No TCP, no Tailscale. Reached with `rex -S unix://<socket>` or any HTTP client with Unix-socket support. Peer-credential auth (`uid 501`). |
| Embedded libghostty | `go.mitchellh.com/libghostty v0.0.0-20261107144202-b13f277ddcb2` -> Ghostty `5813c9461d5a` (7 Nov 2026) |

## Compatibility with libghostty-vt 1.0.2

Ghostty `5813c946` is four commits after `vt-1.0.0`, and `vt-1.0.2` is 193 commits after it.
Between the two, the snapshot sources (`src/terminal/snapshot/{page,screen,snapshot}.zig`) changed only
on the decode side: a restored page keeps spare row capacity, and a pending wrap is kept at any column.
The encoder and the record layout did not change (the 1.0.2 notes also say "snapshot format
unchanged"). Verified for real: `RexProbe` decodes live preview.14 snapshots with the vendored 1.0.2
xcframework (287x84 session with CJK text and scrollback), and the type test round-trips input.

The snapshot byte format is **not** covered by libghostty-vt's ABI promise, so re-check after a Rex
update: read the pin with
`python3 -c "import re,sys;print(re.search(rb'go.mitchellh.com/libghostty\t(\S+)',open(sys.argv[1],'rb').read()).group(1).decode())" <rex binary>`,
then `GIT_TAG` in go-libghostty's `CMakeLists.txt` at that commit.

## What the proof of concept does

1. Control WebSocket `/api/control` (`rex.control.v1`) over the Unix socket: `hello` / `welcome`, then
   `session.list`, `session.attach`, `data.connect`.
2. Data WebSocket `/api/data` (`rex.data.terminal.v1`): binary HELLO (ticket) -> WELCOME (nonce).
3. The stream is a Ghostty snapshot, then raw PTY bytes. The snapshot goes through
   `ghostty_snapshot_decoder_new/ready/next` on a blocking reader (`RexByteQueue`); the decoder's
   `SOURCE_OFFSET` says where the live bytes start.
4. Live bytes pass through `RexStreamFilter`, which extracts `ESC _ rex1;<nonce>;<json> ESC \`
   (`resize`, `theme`, `child_exited`), drops look-alikes with another nonce, and forwards every other
   escape sequence (Kitty graphics APCs included) to the terminal.
5. Typing uses `client.key` (Lua bindings get the first chance); characters without a US-layout key
   go through `com.superlogical.terminal.write`.

The WebSocket client is hand-written (`WebSocketFraming.swift`, `RexWebSocket.swift`) because
URLSession has no Unix sockets and Network.framework's WebSocket protocol cannot set a request path on
a Unix endpoint.

The restored `VTScreen` deliberately has no PTY `write` hook: the server's terminal already answers
queries (DSR, DA), so a client reply would be a duplicate.

## Trying it

```sh
xcrun swift run RexProbe --list                  # sessions on the local server
xcrun swift run RexProbe --session <label|id>    # attach read-only, print the screen
xcrun swift run RexProbe --type-test             # throwaway session: type, verify echo, destroy it
REX_INTEGRATION=1 ./scripts/test.sh RexLiveServerTests   # opt-in read-only live test
```

Attaching registers swift-terminal as a client of the session (Rex shows it in `client.list`). The
probe never prints reconnect tokens or data tickets.

## Not done yet

- `RexRemoteSession` does not conform to `TerminalSessionProtocol` (resize, scroll, selection, search,
  mouse, focus, paste are not wired).
- No RESUME after a dropped data connection (the byte count is the only missing piece), no control
  reconnect with `reconnect_token`.
- No `session.own_block`, so the pane follows whatever size its owner sets.
- Layout (`session.view` windows/splits), session list UI, and `session_view_changed` events.
- Remote transports: `--extra-listen` HTTP, SSH, Tailscale (needs Yu's decision on enabling a listener).
