# CLAUDE.md

This file provides guidance to Claude Code (claude.ai/code) when working with code in this repository.

## Build Commands

```bash
# Terminal library (SPM)
swift build
swift test
./scripts/test.sh                    # Run all tests
./scripts/test.sh Performance        # Run filtered tests

# SwiftTerminal app (Xcode) — quiet output, errors/warnings only
./scripts/build.sh          # Debug
./scripts/build.sh Release  # Release

# Rebuild GhosttyKit.xcframework from source
./scripts/setup-libghostty.sh
```

Do NOT use `xcodebuild` directly — its verbose output consumes excessive context. Always use `scripts/build.sh`.

## Build Prerequisites

`vendor/GhosttyKit.xcframework` is gitignored, so a fresh clone must run
`./scripts/setup-libghostty.sh` before anything else builds. That script needs:

- **Zig matching ghostty's `minimum_zig_version`** (0.16.0 as of upstream `4714732`). The
  version is pinned in mise, but a stale `zig` may sit earlier on `PATH` — run the script as
  `mise exec -- ./scripts/setup-libghostty.sh`. It fails fast with the offending path when the
  version is too old.
- **An Xcode with the Metal Toolchain installed.** Xcode 27 betas ship without it and the shader
  compile fails. The script falls back to the newest installed Xcode that has it; if none does,
  install it with `xcodebuild -downloadComponent MetalToolchain`.

The script defaults to ghostty `main` (`--ref` to pin a tag or commit) and prints the revision it
actually built. Note that `ghostty_action_tag_e` gains members mid-enum upstream, so the header and
the static library must always be regenerated together — never mix a stale `ghostty.h` with a new
`libghostty-internal.a`.

## Architecture

This project has two build targets sharing a monorepo:

- **`Terminal` (SPM library)** — `Sources/Terminal/` — Reusable AppKit-based terminal view library powered by libghostty (GhosttyKit). The primary public API is `TerminalView` (NSView subclass). This is what external consumers `import Terminal` for.
- **`SwiftTerminal` (Xcode app)** — `App/SwiftTerminal/` — macOS application that uses the Terminal library. Built via Xcode project (`.xcodeproj`), not SPM.

GhosttyKit.xcframework is a vendored binary target (built from [Ghostty](https://github.com/ghostty-org/ghostty) via Zig) that provides the terminal emulation C API (`ghostty.h`). The C types (`ghostty_app_t`, `ghostty_surface_t`, `ghostty_config_t`, etc.) are imported as Swift opaque pointers.

**Shell integration** is bundled via `GHOSTTY_RESOURCES_DIR`. libghostty automatically injects shell integration scripts (bash, zsh, fish, elvish, nushell) at shell startup, enabling OSC 7 (working directory reporting) and OSC 133 (semantic prompts / command tracking). The corresponding action handlers (`GHOSTTY_ACTION_PWD`, `GHOSTTY_ACTION_COMMAND_FINISHED`, `GHOSTTY_ACTION_PROMPT_TITLE`) are implemented in `GhosttyApp+Actions.swift`. Per-pane working directories are tracked in `WindowModel.leafWorkingDirectories`.

`Sources/Terminal/Resources/ghostty-resources/` (the shell integration scripts plus the
`xterm-ghostty` terminfo entry) is **generated output** — `setup-libghostty.sh` overwrites it from
the ghostty build. Never hand-edit it; it is the only part of the vendored build that is tracked in
git, so it changes whenever libghostty is updated.

The OSC 7 payload is not a fixed format: bash, zsh, and elvish now report
`kitty-shell-cwd://<host><path>` (previously `file://localhost<path>`), while fish uses its own
built-in reporting. libghostty parses the URL and hands us a plain path via `GHOSTTY_ACTION_PWD`, so
do not parse the scheme in Swift.

## Language & Platform

- Swift 6 (`swiftLanguageModes: [.v6]`), swift-tools-version 6.2
- macOS 26+ only
- AppKit for the library (NSView), SwiftUI for the app shell
- `ApproachableConcurrency` and `MainActor` default isolation enabled
