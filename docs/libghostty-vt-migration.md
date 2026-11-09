# Replace GhosttyKit with libghostty-vt

The former GhosttyKit surface owned the PTY, input processing and renderer through
Ghostty's internal app API. Terminal now owns these layers and links the stable
libghostty-vt 1.0.0 ABI through `GhosttyVt`.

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
  repo-local mise Zig 0.16.0 pin, checksum-verified prebuilt option, and generated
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

- `mise exec -- ./scripts/setup-libghostty.sh`: **FAIL**, intentionally stops
  because stable vt-1.0.0 requires Zig 0.17.x and the task requests Zig 0.16.0.
  This was verified against upstream's tag and packaging documentation. The
  requested toolchain pin was retained; upstream's check was not bypassed.
- `mise exec -- ./scripts/setup-libghostty.sh --prebuilt`: **PASS**, official
  1.0.0 artifact SHA-256 verified, resources regenerated using Zig 0.16.0.
- `./scripts/build.sh`: **PASS**, Debug app build and repository lint/format checks.
  One pre-existing unused `oldNode` warning remains in SplitContainerView.
- `./scripts/test.sh`: **PASS**, 79 tests in 15 suites. Existing API tests plus VT streaming, Unicode, colors,
  screen/scrollback, alternate screen, resize, OSC events/duration, query replies,
  selection/search, key/paste/mouse/focus encoders, real PTY spawn/input/exit,
  close/reaping, real Vim startup/edit/resize/exit, and offscreen renderer/IME.
- App launched successfully and spawned a login zsh. Interactive app actions
  (ls/Vim, resize, split) could not be driven because Computer Use Accessibility
  and Screen Recording permissions remained pending. The app was terminated
  after the launch check. The real PTY tests independently exercise ls, Vim and
  resize; they do not substitute for a visual app/split smoke test.

## Known gaps and follow-up

- Source build verification is blocked on the incompatible Zig requirements.
  Resolve whether to adopt Zig 0.17.x, then run the default setup/build/tests.
  The tested binary is the official stable release, not a locally built library.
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
- Drag selection works, including word/line clicks and rectangular selection,
  but stationary-edge drag autoscroll and extended output gestures remain TODO.
- Search highlights the selected match; simultaneous highlights of all viewport
  matches and incremental time-budgeted searching remain TODO.
- Automatic integration covers zsh/bash/fish. elvish/nushell and arbitrary
  compound custom commands need explicit shell setup. Foreground-process CWD
  polling is not implemented; panes rely on OSC CWD reports and initial CWD.
- A daemon is not implemented. The session protocol and immutable frame/event
  values establish the process boundary but do not yet supply IPC or reconnect.
