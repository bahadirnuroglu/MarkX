#!/bin/bash
# Installs or updates MarkX from the latest release. No Xcode, no Swift, nothing to build:
#   curl -fsSL https://raw.githubusercontent.com/bahadirnuroglu/MarkX/main/scripts/get.sh | bash
set -euo pipefail

URL="${MARKX_URL:-https://github.com/bahadirnuroglu/MarkX/releases/latest/download/MarkX.zip}"
DEST="${MARKX_DEST:-/Applications}"
# On a Mac where this account may not write to /Applications (a managed one, say), it goes into
# the Applications folder of the account instead. MarkX works the same from there.
if [ -z "${MARKX_DEST:-}" ] && [ ! -w "$DEST" ]; then
  DEST="$HOME/Applications"
  mkdir -p "$DEST"
fi
TMP=$(mktemp -d)
trap 'rm -rf "$TMP"' EXIT

echo "MarkX indiriliyor…"
curl -fsSL "$URL" -o "$TMP/MarkX.zip"
ditto -x -k "$TMP/MarkX.zip" "$TMP/out"
[ -d "$TMP/out/MarkX.app" ] || { echo "İndirilen dosyada MarkX.app yok."; exit 1; }

# Close a running copy so it can be replaced. Your library lives elsewhere and is not touched.
if [ -z "${MARKX_DEST:-}" ]; then
  osascript -e 'tell application id "co.hubx.bookmarkx" to quit' >/dev/null 2>&1 || true
  sleep 1
fi
rm -rf "$DEST/MarkX.app"
ditto "$TMP/out/MarkX.app" "$DEST/MarkX.app"
xattr -dr com.apple.quarantine "$DEST/MarkX.app" 2>/dev/null || true

# The browser extension has to sit in a normal folder for Chrome to load it.
EXT="$HOME/MarkX Extension"
if [ -z "${MARKX_NO_EXTENSION:-}" ]; then
  rm -rf "$EXT"
  ditto "$DEST/MarkX.app/Contents/Resources/Extension" "$EXT"
fi

echo "Kuruldu: $DEST/MarkX.app"
if [ -z "${MARKX_NO_OPEN:-}" ]; then open "$DEST/MarkX.app"; fi
echo "Tarayıcı eklentisi: chrome://extensions › Developer mode › Load unpacked › $EXT"
