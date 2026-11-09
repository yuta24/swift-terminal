# swift-terminal

A macOS 26+ terminal app and reusable Swift `Terminal` library, powered by the
stable **libghostty-vt 1.0.0** C ABI (`GhosttyVt`). The app provides tabs, splits,
sidebar, search, appearance settings, and per-pane working directories.

```bash
# Xcode and mise with the repo's tools must already be available.
mise exec -- ./scripts/setup-libghostty.sh --prebuilt
./scripts/build.sh
./scripts/test.sh
```

`vendor/ghostty-vt.xcframework` is generated and ignored by Git. The setup script
pins the release revision and the official artifact's checksum; it regenerates
shell integration, terminfo and themes. Never edit `ghostty-resources` by hand.
No Metal toolchain or system-wide installation is needed.

There is an upstream toolchain mismatch: **vt-1.0.0 requires Zig 0.17.x**, while
the requested repository pin is **0.16.0**. The default source-build command,
`mise exec -- ./scripts/setup-libghostty.sh`, reports this conflict and exits.
Use `--prebuilt` with the current pin. Changing to Zig 0.17.x would allow the
source-build path to run `zig build -Demit-lib-vt=true -Demit-xcframework=true`;
that toolchain change has not been made.

The `TerminalSession` target owns the PTY and VT state using Foundation/Darwin.
Its value-based protocol can later be implemented by a background daemon.
`TerminalView` draws cells with Core Text/Core Graphics and handles keyboard,
IME, selection, clipboard, mouse reporting and scrolling. Call `teardown()`
before discarding a terminal view. Existing `TerminalView`, `SplitNode` and
scrollable wrapper APIs remain; consumers should remove `import GhosttyKit`.

Settings support font family/size, bundled or user Ghostty themes, explicit
foreground/background/cursor/palette colors, and commands. Shell integration is
automatic for zsh, bash and fish; OSC 7 local CWD and OSC 133 command marks feed
the app's existing callbacks.

Known gaps: arbitrary Ghostty config/keybindings, OSC 52/5522 program clipboard
access, Kitty/sixel image rendering, OSC 8 hyperlink metadata, advanced underline
styles, drag autoscroll, and automatic elvish/nushell injection. Search currently
highlights the selected match and runs on the session queue. See the
[migration report and PR description](docs/libghostty-vt-migration.md) for
validation, renderer rationale and remaining work.
