#!/usr/bin/env bash
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
PROJECT_ROOT="$(cd "${SCRIPT_DIR}/.." && pwd)"

if command -v mise &>/dev/null; then
  eval "$(mise activate bash --shims)"
fi

if ! command -v swiftlint &>/dev/null; then
  echo "warning: SwiftLint not installed. Run 'mise install' in the project root." >&2
  if [[ "${CI:-}" == true ]]; then
    exit 1
  fi
  exit 0
fi

cd "$PROJECT_ROOT"
swiftlint lint --strict --quiet --force-exclude .
