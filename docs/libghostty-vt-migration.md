# Replace GhosttyKit with libghostty-vt

The former GhosttyKit surface owned the PTY, input processing and renderer through
Ghostty's internal app API. Terminal now owns these layers and links the stable
libghostty-vt 1.0.2 ABI (upgraded from 1.0.0, see the end of this file) through `GhosttyVt`.

## Implementation

- Session: separate Foundation/Darwin SPM target and value-based protocol,
  `forkpty` login shell spawn, serialized VT access, bounded nonblocking reads,
  queued partial writes with write readiness, TIOCSWINSZ, exit status/runtime,
  descriptor cancellation, child reaping and close escalation. Child-side setup
  is C and avoids Swift allocation after fork. No UI types cross the protocol.
- VT: screen/scrollback, styles, wide/combining graphemes, query replies,
  selection, native search and key/mouse/paste/focus encoders. OSC 7 local URIs
  are decoded once; OSC 133 command durations remain nanoseconds for existing
  notification thresholds. zsh/bash/fish integration uses upstream resources.
- View: Core Text/Core Graphics grid, font fallback, bold/italic/underline,
  colors and inverse/faint/invisible styles, cursor, selection, scrollback and
  marked text. Bounded glyph caching avoids repeated shaping for ordinary text.
  Native scrollbars and font-size actions remain connected.
- App: existing split, sidebar, settings, search and persistence code uses
  Terminal's direction compatibility types instead of GhosttyKit imports.
  `GhosttyApp` remains a settings facade for fonts, themes, palette and command.
- Build: pinned stable source revision, `ghostty-vt.xcframework` binary target,
  repo-local mise Zig 0.17.1 pin, checksum-verified prebuilt option, and generated
  resources. The build wrapper now includes file-prefixed compiler/lint errors
  in its diagnostic filter.

## Renderer choice

Core Text/Core Graphics provides native font fallback, Unicode shaping and
straightforward AppKit/IME coordinates with a small implementation. This favors
correctness and maintainability for a first renderer. Backgrounds are filled
before glyphs so wide cells remain intact. VT updates are coalesced at about
60 Hz, and glyph layouts are cached. Metal could improve throughput later but
would add atlas management, font rasterization and GPU synchronization before
basic terminal behavior was established. Full frame snapshots and synchronous
search should be profiled with large workloads before claiming GPU-level speed.

## Validation

See the final task report for the exact final commands and commit list.

- `mise exec -- ./scripts/setup-libghostty.sh`: **PASS** with Zig 0.17.1 (mise pin).
  Earlier this failed under the previous 0.16.0 pin, which could not compile
  stable vt-1.0.0. Upstream's version check was not bypassed.
- `mise exec -- ./scripts/setup-libghostty.sh --prebuilt`: **PASS**, official
  1.0.0 artifact SHA-256 verified. Resources are regenerated with the mise Zig.
- `./scripts/build.sh`: **PASS**, Debug app build and repository lint/format checks.
  One pre-existing unused `oldNode` warning remains in SplitContainerView.
- `./scripts/test.sh`: **PASS** (via `xcrun swift test`), 79 tests in 15 suites. A bare `swift` from Swiftly 6.3.3 on PATH fails with unknown `-target-arch-variant`. Existing API tests plus VT streaming, Unicode, colors,
  screen/scrollback, alternate screen, resize, OSC events/duration, query replies,
  selection/search, key/paste/mouse/focus encoders, real PTY spawn/input/exit,
  close/reaping, real Vim startup/edit/resize/exit, and offscreen renderer/IME.
- App launched successfully and spawned a login zsh. Interactive app actions
  (ls/Vim, resize, split) could not be driven because Computer Use Accessibility
  and Screen Recording permissions remained pending. The app was terminated
  after the launch check. The real PTY tests independently exercise ls, Vim and
  resize; they do not substitute for a visual app/split smoke test.

## Known gaps and follow-up

- Source build verification now uses a locally built libghostty-vt 1.0.0 with
  Zig 0.17.1, in addition to the official prebuilt artifact.
- General Ghostty configuration, includes, custom keybindings and actions are
  not reproduced. The font, color/theme/palette and command settings exposed by
  this app work. Named themes and plain color files are supported; automatic
  light/dark theme pairs and every Ghostty appearance option are not.
- User copy/paste and bracketed paste work. OSC 52/5522 application clipboard
  read/write requests are left denied by libghostty-vt. Implement an asynchronous
  permission-aware clipboard boundary before enabling them.
- No Kitty/sixel images; no OSC 8 metadata rendering/hit-testing. Plain visible
  HTTP(S) URLs support hover and Command-click, without wrapped-link detection.
- Curly/dotted/dashed underlines currently render as a straight underline;
  double underline is supported. Underline colors, text blink and overline are
  not yet rendered. Full accessibility text navigation also remains TODO. Cursor blink and its basic shapes are supported.
- Drag selection uses the libghostty-vt selection gesture API, including
  stationary-edge autoscroll. Semantic command-output gestures remain TODO.
- Sessions set `GHOSTTY_TERMINAL_OPT_SCROLLBACK_MAX_BYTES` to 10,000,000
  (10 MB), Ghostty's pre-compression default. The library default of 10,000
  bytes is only about one page.
- Search highlights the selected match; simultaneous highlights of all viewport
  matches and incremental time-budgeted searching remain TODO.
- Automatic integration covers zsh/bash/fish. elvish/nushell and arbitrary
  compound custom commands need explicit shell setup. Foreground-process CWD
  polling is not implemented; panes rely on OSC CWD reports and initial CWD.
- A daemon is not implemented. The session protocol and immutable frame/event
  values establish the process boundary but do not yet supply IPC or reconnect.

## Upgrade to 1.0.2 (2026-11-28)

- Pinned to `vt-1.0.2`, commit `573c4a21e02311ae87844af26b6a7a179f82858e`.
  Official xcframework SHA-256 `15477209ce86ad1c944f217e925c84acf796ecc51aba7a935aaa1a7769890bd6` is verified by
  `scripts/setup-libghostty.sh --prebuilt`. The C ABI is unchanged from 1.0.0.
- Relevant fixes: restored snapshots keep a pending wrap at any column (format unchanged), resize/scrollback
  fixes, IL/DL soft-wrap fixes, Kitty placeholder fixes, mouse encoder last-cell tracking, and skin-tone
  emoji modifiers now make text-default emoji two cells wide (mode 2027).
- 1.0.2 ships a newer themes package, so the generated resources were regenerated and the themes checksum re-pinned.
- This is also the Ghostty tree that Rex preview.23 embeds (Ghostty `74d1983f` is an ancestor of `vt-1.0.2`).
