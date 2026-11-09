# CLAUDE.md

## Build commands

```bash
mise exec -- ./scripts/setup-libghostty.sh --prebuilt
./scripts/build.sh          # Debug app
./scripts/build.sh Release
./scripts/test.sh           # All SPM tests
./scripts/test.sh Performance
```

Do NOT invoke `xcodebuild` directly. Always use `scripts/build.sh`, which preserves
its exit status and prints diagnostics. `swift build` / `swift test` are also
available for the SPM library; prefer the scripts for task verification.

## Dependency and prerequisites

The binary target is **GhosttyVt**, at `vendor/ghostty-vt.xcframework` (gitignored).
It exposes the stable libghostty-vt C ABI through `ghostty/vt.h`, pinned to
**vt-1.0.0**, commit `0fa3d577a5614150ff8e2c152de5fb9d5c6d2dec`.
GhosttyKit and Ghostty's internal `ghostty.h` app/surface API are not used.

**Version conflict:** this repository retains the requested mise pin of Zig
**0.16.0**, but upstream vt-1.0.0 requires **0.17.x**. The source build command
`mise exec -- ./scripts/setup-libghostty.sh` therefore fails explicitly with this
pin. Do not silently patch upstream's version check or use an unstable commit.
Until the toolchain requirement is resolved, use `--prebuilt`, which downloads
upstream's official 1.0.0 xcframework and verifies its pinned SHA-256. Its small
terminfo generator works with Zig 0.16.0. All Zig commands use `mise exec --`.
Source builds use `zig build -Demit-lib-vt=true -Demit-xcframework=true` and need
Xcode's Apple SDKs, but do not need the Metal toolchain.

`Sources/Terminal/Resources/ghostty-resources/` is **generated output**. Never
hand-edit it. The setup script regenerates terminfo from the pinned upstream
Zig definition, copies shell integration, and copies the pinned themes package
and licenses. Regenerate the binary, headers, and resources together.

## Architecture

- **TerminalSession** (`Sources/TerminalSession/`): Foundation/Darwin session
  target, independent of AppKit/SwiftUI. `TerminalSessionProtocol` uses value-only
  requests/events. `PTYSession` owns its PTY, child, serial dispatch queue, and
  VT state. C callbacks never touch UI objects. `VTScreen` owns all borrowed C
  handles; immutable `TerminalFrame` values cross to the UI. This boundary is
  intended for a future daemon transport; no daemon is implemented here.
- **CTerminalPTY**: tiny `forkpty`/`execve` helper. Allocate argv/environment in
  the parent; only async-signal-safe operations run in the post-fork child.
- **Terminal** (`Sources/Terminal/`): reusable AppKit view library. `TerminalView`
  renders the grid with Core Text/Core Graphics, caches glyph layouts, implements
  NSTextInputClient, and forwards input through the session protocol. It retains
  its public callbacks and `teardown()` lifecycle. Split direction compatibility
  names are owned by Terminal, not by an imported Ghostty app header.
- **SwiftTerminal** (`App/SwiftTerminal/`): SwiftUI app, sidebar, tabs, splits,
  settings and session persistence. It imports Terminal only.

Automatic shell integration is injected for zsh, bash and fish login shells.
libghostty-vt preserves OSC 133 markers and emits semantic prompt callbacks.
Command completion durations are **nanoseconds**; child runtime callbacks use
**milliseconds**, matching the existing app API.

Unlike the former embed API, libghostty-vt returns **raw OSC 7 strings**. Decode
`file://` and `kitty-shell-cwd://` URIs in the session layer; accept only local
hosts and decode percent escapes exactly once. Never use remote paths as local
pane working directories. OSC 9/1337 bare absolute paths are also supported.

`GhosttyApp` remains as a compatibility settings facade, not a C app singleton.
It supports font, theme/color/palette, and command settings. See README and
`docs/libghostty-vt-migration.md` for migration gaps.

## Platform

Swift 6 / swift-tools-version 6.2, macOS 26+. AppKit for Terminal, SwiftUI for the
app. The session target has no default MainActor isolation; keep all mutable
PTY/VT state on its serial queue. The app enables MainActor default isolation
and ApproachableConcurrency. Run the existing SwiftFormat and SwiftLint scripts
when changing Swift sources.
