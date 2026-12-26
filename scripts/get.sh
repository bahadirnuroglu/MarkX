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
  for _ in $(seq 1 20); do pgrep -x MarkX >/dev/null || break; sleep 0.25; done
  # With a window of its own open (an import, say) it declines to quit. Replaced underneath, the old
  # one would simply stay on screen, so nothing is touched until it is closed.
  if pgrep -x MarkX >/dev/null; then
    echo "MarkX açık ve kapanamadı. Açık penceresini kapatıp ⌘Q ile çık, sonra aynı satırı yeniden çalıştır."
    exit 1
  fi
fi
rm -rf "$DEST/MarkX.app"
ditto "$TMP/out/MarkX.app" "$DEST/MarkX.app"
xattr -dr com.apple.quarantine "$DEST/MarkX.app" 2>/dev/null || true

echo "Kuruldu: $DEST/MarkX.app"
if [ -z "${MARKX_NO_OPEN:-}" ]; then open "$DEST/MarkX.app"; fi
echo "Bundan sonra Spotlight'ta MarkX yazman yeterli."
