#!/usr/bin/env bash
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
PROJECT_ROOT="$(cd "${SCRIPT_DIR}/.." && pwd)"

if command -v mise &>/dev/null; then
  eval "$(mise activate bash --shims)"
fi

if ! command -v swiftformat &>/dev/null; then
  echo "warning: SwiftFormat not installed. Run 'mise install' in the project root." >&2
  exit 0
fi

swiftformat --quiet "$PROJECT_ROOT"
