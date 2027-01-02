#!/usr/bin/env bash
# Build and launch Spatial Interface on a Mac with Xcode + xcodegen.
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

TEAM="${DEVELOPMENT_TEAM:-3B7QGRNY9C}"
xcodebuild \
  -project GestureStudio.xcodeproj \
  -scheme GestureStudio \
  -configuration Debug \
  -derivedDataPath ./build \
  -destination 'platform=macOS,arch=arm64' \
  DEVELOPMENT_TEAM="${TEAM}" \
  -allowProvisioningUpdates \
  build

APP="./build/Build/Products/Debug/Spatial Interface.app"
if [[ ! -d "$APP" ]]; then
  echo "Built app not found at $APP" >&2
  exit 1
fi
open "$APP"
