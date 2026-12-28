#!/bin/bash
# Builds SaveX on this Mac and puts it in /Applications. Run it again any time to update.
# No Apple signing involved: the app is built here, so macOS has nothing to complain about.
set -euo pipefail
cd "$(dirname "$0")/.."

if ! command -v swift >/dev/null 2>&1; then
  echo "Swift bulunamadı. Önce şunu çalıştır, kurulum bitince bu betiği yeniden başlat:"
  echo "  xcode-select --install"
  exit 1
fi

DEST="${MARKX_DEST:-/Applications}"
echo "SaveX derleniyor (ilk seferde birkaç dakika sürebilir)…"
./scripts/build-app.sh >/dev/null

# Close a running copy so it can be replaced; the library is elsewhere and is not touched.
osascript -e 'tell application id "co.hubx.bookmarkx" to quit' >/dev/null 2>&1 || true
sleep 1
rm -rf "$DEST/SaveX.app"
# The app's earlier name.
[ "$(defaults read "$DEST/MarkX.app/Contents/Info" CFBundleIdentifier 2>/dev/null)" = co.hubx.bookmarkx ] && rm -rf "$DEST/MarkX.app"
cp -R build/SaveX.app "$DEST/SaveX.app"
echo "Kuruldu: $DEST/SaveX.app"

if [ -z "${MARKX_NO_OPEN:-}" ]; then open "$DEST/SaveX.app"; fi
