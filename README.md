# swift-terminal

[![CI](https://github.com/yuta24/swift-terminal/actions/workflows/ci.yml/badge.svg?branch=main)](https://github.com/yuta24/swift-terminal/actions/workflows/ci.yml)

A macOS 26+ terminal app and reusable Swift `Terminal` library, powered by the
stable **libghostty-vt 1.0.2** C ABI (`GhosttyVt`). The app provides tabs, splits,
sidebar, search, appearance settings, and per-pane working directories.

```bash
# Xcode and mise with the repo's tools must already be available.
mise exec -- ./scripts/setup-libghostty.sh
./scripts/build.sh
./scripts/test.sh
```

Local and CI builds use `.build/xcode` for DerivedData by default. The Debug app
is at `.build/xcode/Build/Products/Debug/SwiftTerminal.app`, and the `Built:` line
prints its absolute path. Set `DERIVED_DATA=xcode` to use Xcode's configured
DerivedData location (`~/Library/Developer/Xcode/DerivedData` by default).

Local builds automatically use ad-hoc signing when the project's development
team has no valid signing certificate with a private key in your keychain.
With ad-hoc signing, macOS may ask you to grant permissions such as Notifications
and Accessibility again after each build.
If team signing fails because your keychain is locked (for example, over SSH), run `SIGNING=adhoc ./scripts/build.sh`.

On pull requests and pushes to `main`, CI sets up the prebuilt libghostty-vt on
macOS, checks Swift formatting and lint, runs the Swift package tests, and
builds an unsigned Debug app.

`vendor/ghostty-vt.xcframework` is generated and ignored by Git. The setup script
pins the release revision and the official artifact's checksum; it regenerates
shell integration, terminfo and themes. The themes are downloaded at setup and
not kept in Git. Never edit `ghostty-resources` by hand.
No Metal toolchain or system-wide installation is needed.

Source builds require **Zig 0.17.x** (the repo pins **0.17.1** in `mise.toml`)
and run `zig build -Demit-lib-vt=true -Demit-xcframework=true`. `--prebuilt` can
still download the official 1.0.2 xcframework and verify its checksum.

The `TerminalSession` target owns the PTY and VT state using Foundation/Darwin.
Its value-based protocol can later be implemented by a background daemon.
New sessions set a 10 MB scrollback cap (`GHOSTTY_TERMINAL_OPT_SCROLLBACK_MAX_BYTES`).
`TerminalView` draws cells with Core Text/Core Graphics and handles keyboard,
IME, selection, clipboard, mouse reporting and scrolling. Call `teardown()`
before discarding a terminal view. Existing `TerminalView`, `SplitNode` and
scrollable wrapper APIs remain; consumers should remove `import GhosttyKit`.

Settings support font family/size, bundled or user Ghostty themes, explicit
foreground/background/cursor/palette colors, and commands. Shell integration is
automatic for zsh, bash and fish; OSC 7 local CWD and OSC 133 command marks feed
the app's existing callbacks.

Programs can use the clipboard with OSC 52 (for example tmux or Neovim copying
over ssh). As in Ghostty, `clipboard-write` defaults to `allow` and
`clipboard-read` to `ask`; both take `allow`, `ask` or `deny` in the Ghostty
config file. Asking shows a sheet on the pane's window. A read waits for the
answer (denied after 60 seconds, or when the pane closes); a write does not
stop the output, copies once allowed, and a newer write from the same pane
replaces a question still open. Only the focused pane is asked (its window
is key and the pane has the keyboard focus); other panes, visible or not, are
denied without a question, and a question ends when the focus moves away, the
pane is hidden or occluded, or it leaves its window. A settings reload that makes the policy
stricter denies questions already open. A theme sets colors only, never the
clipboard policy. Only the
standard clipboard is used. Rex panes copy to this Mac's clipboard but do not
answer reads, since the reply would not reach the program.

Known gaps: arbitrary Ghostty config/keybindings, OSC 5522 (Kitty clipboard)
permission grants, Kitty/sixel image rendering, OSC 8 hyperlink metadata, advanced underline
styles, and automatic elvish/nushell injection. Search currently
highlights the selected match and runs on the session queue. See the
[migration report and PR description](docs/libghostty-vt-migration.md) for
validation, renderer rationale and remaining work.

## herdr-core terminals on macOS

Start a local core with `hc server start` (tested with hc 0.1.22). **New herdr-core
Terminal** creates a login shell. **Open herdr-core Terminal…** opens an existing
running terminal. Closing its tab detaches the view. The program keeps running,
and restoring a saved tab attaches to the same terminal. Splitting the tab opens
a local shell in the new pane. The app waits for a stopped core to return.

The app uses `HC_SOCKET` from its process environment when set. Otherwise it
looks for the session socket under `$XDG_RUNTIME_DIR/herdr-core`, then uses
`/run/user/<uid>/herdr-core` when the runtime directory exists, or the session
directory under `$XDG_STATE_HOME/herdr-core` (normally `~/.local/state/herdr-core`).
Finder and Dock launches normally do not inherit the shell's `HC_SOCKET` or
`HC_SESSION`. In that case the app uses the `default` session. It cannot discover
a custom socket configured in herdr-core's `config.toml`; support for its
`socket` setting would allow GUI launches to find that endpoint.

To run the isolated integration test, use `HC_INTEGRATION=1 scripts/test.sh HerdrCoreIntegrationTests`.
Set `HC_BINARY` to the absolute path of hc if it is outside PATH. The test starts
a dedicated core with its own home, session and socket, then removes its terminals
and stops that core.

## Mods

Add a JavaScript panel to the right or bottom of each window by placing a
`mod.json` and `main.js` in `~/.config/swiftterminal/mods/<id>/`. Mods reload
when you save. See the [mod guide](docs/mods/AGENTS.md),
[API types](docs/mods/swift-terminal.d.ts), and [examples](docs/mods/examples/).

## License

swift-terminal is released under the [MIT License](LICENSE).

The app embeds QuickJS ([quickjs-ng](https://github.com/quickjs-ng/quickjs)),
distributed under the [MIT License](Sources/CQuickJS/LICENSE).

`Sources/Terminal/Resources/ghostty-resources/` bundles files generated from
pinned upstream sources. They keep their own licenses:

- Ghostty shell integration and terminfo: MIT, Mitchell Hashimoto and Ghostty
  contributors ([`ghostty/LICENSE`](Sources/Terminal/Resources/ghostty-resources/ghostty/LICENSE)).
  The bash integration includes [bash-preexec](https://github.com/rcaloras/bash-preexec) (MIT).

These are not in this repository. `scripts/setup-libghostty.sh` builds or
downloads them, and the app built from them bundles them:

- libghostty-vt (`vendor/ghostty-vt.xcframework`): MIT, Ghostty contributors.
- Color themes: the iTerm2-Color-Schemes collection as packaged by Ghostty, MIT
  (the setup script saves its license as `ghostty/themes/LICENSE`). Each
  individual theme remains the work of its author.
