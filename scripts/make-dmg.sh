#!/bin/bash
# Packages a built TMacs.app into a drag-to-Applications DMG.
# Usage: scripts/make-dmg.sh [path/to/TMacs.app] [output.dmg]
set -euo pipefail
cd "$(dirname "$0")/.."
APP="${1:-build/TMacs.app}"
OUT="${2:-build/TMacs.dmg}"
[ -d "$APP" ] || { echo "No app at $APP (run scripts/build-local-app.sh first)" >&2; exit 1; }
STAGE="$(mktemp -d)"
trap 'rm -rf "$STAGE"' EXIT
cp -R "$APP" "$STAGE/TMacs.app"
ln -s /Applications "$STAGE/Applications"
rm -f "$OUT"
hdiutil create -volname "TMacs" -srcfolder "$STAGE" -ov -format UDZO "$OUT" >/dev/null
echo "Wrote $OUT"
