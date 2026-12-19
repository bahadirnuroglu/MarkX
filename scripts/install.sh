#!/bin/bash
# Builds MarkX on this Mac and puts it in /Applications. Run it again any time to update.
# No Apple signing involved: the app is built here, so macOS has nothing to complain about.
set -euo pipefail
cd "$(dirname "$0")/.."

if ! command -v swift >/dev/null 2>&1; then
  echo "Swift bulunamadı. Önce şunu çalıştır, kurulum bitince bu betiği yeniden başlat:"
  echo "  xcode-select --install"
  exit 1
fi

DEST="${MARKX_DEST:-/Applications}"
echo "MarkX derleniyor (ilk seferde birkaç dakika sürebilir)…"
./scripts/build-app.sh >/dev/null

# Close a running copy so it can be replaced; the library is elsewhere and is not touched.
osascript -e 'tell application id "co.hubx.bookmarkx" to quit' >/dev/null 2>&1 || true
sleep 1
rm -rf "$DEST/MarkX.app"
cp -R build/MarkX.app "$DEST/MarkX.app"
echo "Kuruldu: $DEST/MarkX.app"

if [ -z "${MARKX_NO_OPEN:-}" ]; then open "$DEST/MarkX.app"; fi
echo "Tarayıcı eklentisi için: chrome://extensions › Developer mode › Load unpacked › $(pwd)/Extension"
