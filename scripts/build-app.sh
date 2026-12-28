#!/bin/bash
# Builds the app and wraps it in build/SaveX.app
# (The app has had two earlier names. The Swift target is still BookmarkX and the program inside is still MarkX,
# which copies from before the rename look for when they update; what the user sees is SaveX.)
set -euo pipefail
cd "$(dirname "$0")/.."

# MARKX_BIN: use a binary built some other way (scripts/package.sh builds one for both Apple Silicon and Intel).
BIN="${MARKX_BIN:-}"
if [ -z "$BIN" ]; then
  swift build -c release
  BIN=.build/release/BookmarkX
fi

APP=build/SaveX.app
rm -rf "$APP" build/MarkX.app
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"
cp "$BIN" "$APP/Contents/MacOS/MarkX"
cp Resources/Info.plist "$APP/Contents/Info.plist"
cp Resources/MarkX.icns Resources/savex-wordmark-white.svg Resources/markx-menubar.svg Resources/intro.mp4 Resources/intro.m4a Resources/scene1.m4a Resources/scene2.m4a Resources/scene3.m4a Resources/x-bookmarks.js "$APP/Contents/Resources/"
# Pictures for the introduction's cards, if any have been added.
if [ -d Resources/IntroImages ]; then cp -R Resources/IntroImages "$APP/Contents/Resources/IntroImages"; fi
# The browser extension rides along, so a downloaded app has everything.
cp -R Extension "$APP/Contents/Resources/Extension"
codesign --force --sign - "$APP" >/dev/null 2>&1

echo "$APP"
