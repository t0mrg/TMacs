#!/bin/bash
# Submits a zip or DMG to Apple's notary service and waits. Fails, printing Apple's log, unless it is accepted.
# Needs APPLE_ID, APPLE_TEAM_ID and APPLE_APP_PASSWORD (an app-specific password) in the environment.
# Usage: scripts/notarize.sh path/to/file
set -euo pipefail
FILE="$1"
AUTH=(--apple-id "$APPLE_ID" --team-id "$APPLE_TEAM_ID" --password "$APPLE_APP_PASSWORD")
RESULT="$(mktemp)"
trap 'rm -f "$RESULT"' EXIT
# notarytool can exit successfully for a rejected submission, so the status is checked explicitly.
xcrun notarytool submit "$FILE" "${AUTH[@]}" --wait --timeout 30m --output-format json > "$RESULT" || true
STATUS="$(plutil -extract status raw -o - "$RESULT" 2>/dev/null || true)"
ID="$(plutil -extract id raw -o - "$RESULT" 2>/dev/null || true)"
echo "Notarization of $(basename "$FILE"): ${STATUS:-no result} ${ID}"
[ "$STATUS" = Accepted ] && exit 0
cat "$RESULT"
[ -n "$ID" ] && xcrun notarytool log "$ID" "${AUTH[@]}" || true
exit 1
