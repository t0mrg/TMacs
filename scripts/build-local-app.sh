#!/bin/bash
# Builds a Release TMacs.app (ad-hoc signed, for local use) into ./build/TMacs.app
# Requires Xcode and XcodeGen. Usage: scripts/build-local-app.sh [--open]
set -euo pipefail
cd "$(dirname "$0")/.."
xcodegen generate >/dev/null
# TMACS_UNIVERSAL=1 builds for both Apple silicon and Intel (used for releases).
EXTRA=()
[ "${TMACS_UNIVERSAL:-}" = 1 ] && EXTRA=(ARCHS="arm64 x86_64" ONLY_ACTIVE_ARCH=NO)
xcodebuild -project TMacs.xcodeproj -scheme TMacs -configuration Release \
  -destination 'platform=macOS' -derivedDataPath build/DerivedData \
  -skipPackagePluginValidation CODE_SIGN_IDENTITY=- ${EXTRA[@]+"${EXTRA[@]}"} build >/dev/null
APP="build/DerivedData/Build/Products/Release/TMacs.app"
rm -rf build/TMacs.app
cp -R "$APP" build/TMacs.app
echo "Built $(pwd)/build/TMacs.app"
[ "${1:-}" = "--open" ] && open build/TMacs.app || true
