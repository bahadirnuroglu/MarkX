#!/bin/bash
# Installs or updates SaveX from the latest release. No Xcode, no Swift, nothing to build:
#   curl -fsSL https://raw.githubusercontent.com/bahadirnuroglu/MarkX/main/scripts/get.sh | bash
set -euo pipefail

URL="${MARKX_URL:-https://github.com/bahadirnuroglu/MarkX/releases/latest/download/MarkX.zip}"
DEST="${MARKX_DEST:-/Applications}"
# On a Mac where this account may not write to /Applications (a managed one, say), it goes into
# the Applications folder of the account instead. SaveX works the same from there.
if [ -z "${MARKX_DEST:-}" ] && [ ! -w "$DEST" ]; then
  DEST="$HOME/Applications"
  mkdir -p "$DEST"
fi
TMP=$(mktemp -d)
trap 'rm -rf "$TMP"' EXIT

echo "SaveX indiriliyor…"
curl -fsSL "$URL" -o "$TMP/MarkX.zip"
ditto -x -k "$TMP/MarkX.zip" "$TMP/out"
[ -d "$TMP/out/MarkX.app" ] || { echo "İndirilen dosyada uygulama yok."; exit 1; }

# Close a running copy so it can be replaced. Your library lives elsewhere and is not touched.
if [ -z "${MARKX_DEST:-}" ]; then
  osascript -e 'tell application id "co.hubx.bookmarkx" to quit' >/dev/null 2>&1 || true
  for _ in $(seq 1 20); do pgrep -x MarkX >/dev/null || break; sleep 0.25; done
  # With a window of its own open (an import, say) it declines to quit. Replaced underneath, the old
  # one would simply stay on screen, so nothing is touched until it is closed.
  if pgrep -x MarkX >/dev/null; then
    echo "SaveX açık ve kapanamadı. Açık penceresini kapatıp ⌘Q ile çık, sonra aynı satırı yeniden çalıştır."
    exit 1
  fi
fi
# It was called MarkX before. The old file takes the new name first, so the Dock and "open at login" follow it.
OLD="$DEST/MarkX.app"
if [ "$(defaults read "$OLD/Contents/Info" CFBundleIdentifier 2>/dev/null)" = co.hubx.bookmarkx ]; then
  if [ -e "$DEST/SaveX.app" ]; then rm -rf "$OLD"; else mv "$OLD" "$DEST/SaveX.app"; fi
fi
rm -rf "$DEST/SaveX.app"
ditto "$TMP/out/MarkX.app" "$DEST/SaveX.app"
xattr -dr com.apple.quarantine "$DEST/SaveX.app" 2>/dev/null || true

echo "Kuruldu: $DEST/SaveX.app"
if [ -z "${MARKX_NO_OPEN:-}" ]; then open "$DEST/SaveX.app"; fi
echo "Bundan sonra Spotlight'ta SaveX yazman yeterli."
