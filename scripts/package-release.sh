#!/usr/bin/env bash
# Build a universal AgentCalendar.app, zip it for GitHub Releases and render the Homebrew Cask.
# Usage: VERSION=0.2.0 bash scripts/package-release.sh
set -euo pipefail

ROOT_DIR="$(cd "$(dirname "$0")/.." && pwd)"
APP_NAME="AgentCalendar"
VERSION="${VERSION:-0.1.0}"
VERSION="${VERSION#v}"
REPO="${GITHUB_REPOSITORY:-Stone01sr/AgentCalendar}"
DIST_DIR="$ROOT_DIR/dist"
ZIP_NAME="$APP_NAME-$VERSION-universal.zip"
ZIP_PATH="$DIST_DIR/$ZIP_NAME"
CASK_PATH="$DIST_DIR/agentcalendar.rb"

echo "==> Building universal $APP_NAME.app v$VERSION"
VERSION="$VERSION" UNIVERSAL=1 bash "$ROOT_DIR/scripts/bundle-app.sh"

echo "==> Verifying architectures"
lipo -info "$DIST_DIR/$APP_NAME.app/Contents/MacOS/$APP_NAME"

echo "==> Creating $ZIP_NAME"
rm -f "$ZIP_PATH"
ditto -c -k --sequesterRsrc --keepParent "$DIST_DIR/$APP_NAME.app" "$ZIP_PATH"

SHA256="$(shasum -a 256 "$ZIP_PATH" | awk '{print $1}')"
bash "$ROOT_DIR/scripts/render-cask.sh" "$VERSION" "$SHA256" "$REPO" > "$CASK_PATH"

echo "==> Done"
echo "    zip:    $ZIP_PATH"
echo "    sha256: $SHA256"
echo "    cask:   $CASK_PATH"
