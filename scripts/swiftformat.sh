#!/usr/bin/env bash
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
PROJECT_ROOT="$(cd "${SCRIPT_DIR}/.." && pwd)"

if command -v mise &>/dev/null; then
  eval "$(mise activate bash --shims)"
fi

if ! command -v swiftformat &>/dev/null; then
  echo "warning: SwiftFormat not installed. Run 'mise install' in the project root." >&2
  if [[ "${CI:-}" == true || "${1:-}" == --lint ]]; then
    exit 1
  fi
  exit 0
fi

# Xcode's build phase calls this script without arguments.
if [[ "${CI:-}" == true || "${1:-}" == --lint ]]; then
  swiftformat --lint "$PROJECT_ROOT"
else
  swiftformat --quiet "$PROJECT_ROOT"
fi
