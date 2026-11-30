#!/usr/bin/env bash
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
PROJECT_ROOT="$(cd "${SCRIPT_DIR}/.." && pwd)"
PROJECT="${PROJECT_ROOT}/App/SwiftTerminal/SwiftTerminal.xcodeproj"
SCHEME="SwiftTerminal"
CONFIGURATION="${1:-Debug}"

XCODEBUILD_ARGS=(-quiet)
if [[ "${CI:-}" == true ]]; then
    # Keep this checkout's Xcode intermediates out of the shared DerivedData directory.
    PROJECT_HASH="$(printf '%s' "$PROJECT" | shasum -a 256 | cut -c1-12)"
    XCODEBUILD_ARGS+=(-derivedDataPath "${PROJECT_ROOT}/.build/SwiftTerminal-${PROJECT_HASH}")
fi
if [[ -n "${CODE_SIGNING_ALLOWED:-}" ]]; then
    XCODEBUILD_ARGS+=("CODE_SIGNING_ALLOWED=${CODE_SIGNING_ALLOWED}")
fi

if xcodebuild \
    -project "$PROJECT" \
    -scheme "$SCHEME" \
    -configuration "$CONFIGURATION" \
    build \
    "${XCODEBUILD_ARGS[@]}"; then
    echo "Build succeeded (${CONFIGURATION})"
else
    EXIT_CODE=$?
    echo "Build failed (${CONFIGURATION})" >&2
    exit $EXIT_CODE
fi
