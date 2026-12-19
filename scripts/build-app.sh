#!/bin/bash
# Builds the app and wraps it in build/MarkX.app
# (The Swift target is still called BookmarkX; only the product the user sees is MarkX.)
set -euo pipefail
cd "$(dirname "$0")/.."

swift build -c release

APP=build/MarkX.app
rm -rf "$APP" build/BookmarkX.app
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"
cp .build/release/BookmarkX "$APP/Contents/MacOS/MarkX"
cp Resources/Info.plist "$APP/Contents/Info.plist"
cp Resources/MarkX.icns Resources/markx-wordmark-white.svg Resources/markx-menubar.svg "$APP/Contents/Resources/"
codesign --force --sign - "$APP" >/dev/null 2>&1

echo "$APP"
