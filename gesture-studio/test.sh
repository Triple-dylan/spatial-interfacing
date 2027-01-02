#!/usr/bin/env bash
# Run Spatial Interface unit tests (macOS scheme).
set -euo pipefail
ROOT="$(cd "$(dirname "$0")" && pwd)"
cd "$ROOT"

XCODEGEN="${XCODEGEN:-/opt/homebrew/bin/xcodegen}"
if [[ ! -x "$XCODEGEN" ]]; then
  XCODEGEN="$(command -v xcodegen || true)"
fi
if [[ -z "${XCODEGEN}" ]]; then
  echo "xcodegen not found. Install it or set XCODEGEN=/path/to/xcodegen" >&2
  exit 1
fi

"$XCODEGEN" generate

TEAM_ARGS=()
if [[ -n "${DEVELOPMENT_TEAM:-}" ]]; then
  TEAM_ARGS+=(DEVELOPMENT_TEAM="${DEVELOPMENT_TEAM}")
fi

xcodebuild \
  -project GestureStudio.xcodeproj \
  -scheme GestureStudio \
  -configuration Debug \
  -derivedDataPath ./build \
  -destination 'platform=macOS' \
  CODE_SIGNING_ALLOWED="${CODE_SIGNING_ALLOWED:-YES}" \
  ${TEAM_ARGS[@]+"${TEAM_ARGS[@]}"} \
  test
