#!/usr/bin/env bash
set -euo pipefail

ROOT_DIR="$(cd "$(dirname "$0")/.." && pwd)"
APP_NAME="AgentCalendar"
VERSION="${VERSION:-0.1.0}"
ARCH="$(uname -m)"
DIST_DIR="$ROOT_DIR/dist"
APP_BUNDLE="$DIST_DIR/$APP_NAME.app"
DMG_NAME="$APP_NAME-v$VERSION-$ARCH.dmg"
DMG_PATH="$DIST_DIR/$DMG_NAME"

SKIP_BUILD="false"
if [[ "${1:-}" == "--skip-build" ]]; then
  SKIP_BUILD="true"
fi

if [[ "$SKIP_BUILD" != "true" || ! -d "$APP_BUNDLE" ]]; then
  bash "$ROOT_DIR/scripts/bundle-app.sh"
fi

STAGE_DIR="$(mktemp -d "/tmp/agentcalendar-dmg.XXXXXX")"
trap 'rm -rf "$STAGE_DIR"' EXIT

echo "[1/2] Preparing DMG staging folder..."
ditto "$APP_BUNDLE" "$STAGE_DIR/$APP_NAME.app"
ln -s /Applications "$STAGE_DIR/Applications"

echo "[2/2] Creating compressed DMG at $DMG_PATH..."
rm -f "$DMG_PATH"
hdiutil create \
  -volname "$APP_NAME" \
  -srcfolder "$STAGE_DIR" \
  -ov \
  -format UDZO \
  "$DMG_PATH" >/dev/null

ls -lh "$DMG_PATH"
echo "Done! DMG ready at: $DMG_PATH"
