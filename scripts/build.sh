#!/usr/bin/env bash
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
PROJECT_ROOT="$(cd "${SCRIPT_DIR}/.." && pwd)"
PROJECT="${PROJECT_ROOT}/App/SwiftTerminal/SwiftTerminal.xcodeproj"
SCHEME="SwiftTerminal"
CONFIGURATION="${1:-Debug}"

set +eo pipefail
xcodebuild \
    -project "$PROJECT" \
    -scheme "$SCHEME" \
    -configuration "$CONFIGURATION" \
    build \
    -quiet 2>&1 | grep -E "(Build |error:|warning:|BUILD FAILED|$)" || true
EXIT_CODE=${PIPESTATUS[0]}
set -eo pipefail

if [[ $EXIT_CODE -eq 0 ]]; then
    echo "Build succeeded (${CONFIGURATION})"
else
    echo "Build failed (${CONFIGURATION})" >&2
    exit $EXIT_CODE
fi
