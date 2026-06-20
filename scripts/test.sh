#!/usr/bin/env bash
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
PROJECT_ROOT="$(cd "${SCRIPT_DIR}/.." && pwd)"

FILTER="${1:-}"

cd "$PROJECT_ROOT"

CMD=(swift test)
if [[ -n "$FILTER" ]]; then
    CMD+=(--filter "$FILTER")
fi

"${CMD[@]}"
