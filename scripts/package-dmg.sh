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
BG_SCRIPT="$ROOT_DIR/scripts/generate-dmg-background.swift"
BG_IMAGE="$ROOT_DIR/assets/dmg-background.tiff"

SKIP_BUILD="false"
if [[ "${1:-}" == "--skip-build" ]]; then
  SKIP_BUILD="true"
fi

if [[ "$SKIP_BUILD" != "true" || ! -d "$APP_BUNDLE" ]]; then
  bash "$ROOT_DIR/scripts/bundle-app.sh"
fi

if [[ ! -f "$BG_IMAGE" || "$BG_SCRIPT" -nt "$BG_IMAGE" ]]; then
  echo "[1/5] Generating Retina DMG background..."
  swift -module-cache-path /tmp/swift-module-cache "$BG_SCRIPT" "$BG_IMAGE"
else
  echo "[1/5] Using existing Retina DMG background at $BG_IMAGE..."
fi

WORK_DIR="$(mktemp -d "/tmp/agentcalendar-dmg.XXXXXX")"
STAGE_DIR="$WORK_DIR/stage"
RW_DMG="$WORK_DIR/$APP_NAME-rw.dmg"
DEVICE=""
MOUNT_DIR=""

cleanup() {
  if [[ -n "${DEVICE:-}" ]]; then
    hdiutil detach "$DEVICE" -quiet 2>/dev/null || hdiutil detach "$DEVICE" -force -quiet 2>/dev/null || true
  fi
  rm -rf "$WORK_DIR"
}
trap cleanup EXIT

mkdir -p "$STAGE_DIR"

echo "[2/5] Preparing DMG staging folder..."
ditto "$APP_BUNDLE" "$STAGE_DIR/$APP_NAME.app"
ln -s /Applications "$STAGE_DIR/Applications"
mkdir -p "$STAGE_DIR/.background"
cp "$BG_IMAGE" "$STAGE_DIR/.background/background.tiff"

STAGE_SIZE_MB="$(du -sm "$STAGE_DIR" | awk '{print $1}')"
DMG_SIZE_MB=$((STAGE_SIZE_MB + 25))
if (( DMG_SIZE_MB < 30 )); then
  DMG_SIZE_MB=30
fi

echo "[3/5] Creating temporary writable HFS+ DMG (${DMG_SIZE_MB}MB)..."
hdiutil create \
  -srcfolder "$STAGE_DIR" \
  -volname "$APP_NAME" \
  -fs HFS+ \
  -fsargs "-c c=64,a=16,e=16" \
  -format UDRW \
  -size "${DMG_SIZE_MB}m" \
  "$RW_DMG" >/dev/null

# Ensure no stale volume with the same name collides in Finder
if [[ -d "/Volumes/$APP_NAME" ]]; then
  hdiutil detach "/Volumes/$APP_NAME" -quiet 2>/dev/null || true
fi

echo "[4/5] Applying Finder window layout and icon styling..."
ATTACH_OUT="$(hdiutil attach -readwrite -noverify -noautoopen "$RW_DMG")"
MOUNT_LINE="$(printf '%s\n' "$ATTACH_OUT" | awk -F'\t' '/\/Volumes\// {print $0; exit}')"
DEVICE="$(printf '%s\n' "$MOUNT_LINE" | awk -F'\t' '{print $1}' | sed 's/[[:space:]]*$//')"
MOUNT_DIR="$(printf '%s\n' "$MOUNT_LINE" | awk -F'\t' '{print $NF}' | sed 's/[[:space:]]*$//')"

if [[ -z "$DEVICE" || -z "$MOUNT_DIR" || ! -d "$MOUNT_DIR" ]]; then
  echo "Error: Failed to attach writable DMG. Output was:" >&2
  printf '%s\n' "$ATTACH_OUT" >&2
  exit 1
fi

if [[ -f "$ROOT_DIR/assets/AppIcon.icns" ]]; then
  cp "$ROOT_DIR/assets/AppIcon.icns" "$MOUNT_DIR/.VolumeIcon.icns"
fi
if command -v SetFile >/dev/null 2>&1 && [[ -f "$MOUNT_DIR/.VolumeIcon.icns" ]]; then
  SetFile -a C "$MOUNT_DIR"
fi
chflags hidden "$MOUNT_DIR/.background" "$MOUNT_DIR/.VolumeIcon.icns" 2>/dev/null || true

VOL_NAME="$(basename "$MOUNT_DIR")"

osascript <<EOF
tell application "Finder"
  repeat 20 times
    if exists disk "$VOL_NAME" then exit repeat
    delay 0.5
  end repeat
  if not (exists disk "$VOL_NAME") then
    error "Timed out waiting for disk $VOL_NAME in Finder"
  end if

  tell disk "$VOL_NAME"
    open
    delay 1
    set current view of container window to icon view
    set toolbar visible of container window to false
    set statusbar visible of container window to false
    set pathbar visible of container window to false
    set sidebar width of container window to 0
    set the bounds of container window to {200, 160, 860, 628}

    set viewOptions to the icon view options of container window
    set arrangement of viewOptions to not arranged
    set icon size of viewOptions to 128
    set text size of viewOptions to 13
    set label position of viewOptions to bottom
    set background color of viewOptions to {61166, 62194, 63479}
    set background picture of viewOptions to file ".background:background.tiff"

    set position of item "$APP_NAME.app" of container window to {185, 163}
    set position of item "Applications" of container window to {475, 163}
    try
      set position of item ".background" of container window to {330, 600}
    end try
    try
      set position of item ".VolumeIcon.icns" of container window to {330, 600}
    end try

    update without registering applications
    delay 2
    close
    open
    delay 1
    close
  end tell
end tell
EOF

DS_READY="false"
for _ in {1..20}; do
  if [[ -s "$MOUNT_DIR/.DS_Store" ]]; then
    DS_READY="true"
    break
  fi
  sleep 0.5
done

if [[ "$DS_READY" != "true" ]]; then
  echo "Error: Finder did not write a non-empty .DS_Store inside $MOUNT_DIR" >&2
  exit 1
fi

sync
rm -rf "$MOUNT_DIR/.fseventsd" 2>/dev/null || true

if ! hdiutil detach "$DEVICE" >/dev/null 2>&1; then
  sleep 2
  hdiutil detach "$DEVICE" >/dev/null 2>&1 || hdiutil detach "$DEVICE" -force >/dev/null
fi
DEVICE=""
MOUNT_DIR=""

echo "[5/5] Converting to compressed DMG at $DMG_PATH..."
mkdir -p "$DIST_DIR"
rm -f "$DMG_PATH"
hdiutil convert "$RW_DMG" -format UDZO -imagekey zlib-level=9 -o "$DMG_PATH" >/dev/null

ls -lh "$DMG_PATH"
echo "Done! DMG ready at: $DMG_PATH"
