#!/usr/bin/env bash
set -euo pipefail

ROOT_DIR="$(cd "$(dirname "$0")/.." && pwd)"
APP_BUNDLE="$ROOT_DIR/build/MacView.app"
VERSION="${1:-1.4.1}"
OUT_DMG="${2:-/tmp/MacView-${VERSION}-arm64.dmg}"

if [ ! -d "$APP_BUNDLE" ]; then
    echo "Error: $APP_BUNDLE not found. Run ./scripts/build_app.sh first." >&2
    exit 1
fi

STAGE_DIR="$(mktemp -d /tmp/macview-dmg-stage.XXXXXX)"
trap 'rm -rf "$STAGE_DIR"' EXIT

cp -R "$APP_BUNDLE" "$STAGE_DIR/MacView.app"
ln -s /Applications "$STAGE_DIR/Applications"

rm -f "$OUT_DMG"
hdiutil create -volname "MacView $VERSION" \
    -srcfolder "$STAGE_DIR" \
    -ov -format UDZO \
    "$OUT_DMG"

echo "==> Created DMG: $OUT_DMG"
shasum -a 256 "$OUT_DMG"
