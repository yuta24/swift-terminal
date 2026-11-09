#!/usr/bin/env bash
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
PROJECT_ROOT="$(cd "${SCRIPT_DIR}/.." && pwd)"

FILTER="${1:-}"

cd "$PROJECT_ROOT"

# Use the selected Xcode toolchain. A Swiftly (or other) `swift` on PATH can
# fail to compile this macOS project, e.g. with unknown -target-arch-variant.
CMD=(xcrun swift test)
if [[ -n "$FILTER" ]]; then
    CMD+=(--filter "$FILTER")
fi

"${CMD[@]}"
