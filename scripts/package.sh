#!/bin/bash
# Builds SaveX for Apple Silicon and Intel and zips it for a GitHub release: build/MarkX.zip
# Publish with:  gh release create vX.Y build/MarkX.zip
set -euo pipefail
cd "$(dirname "$0")/.."

swift build -c release --arch arm64 --arch x86_64
BIN=$(find .build -path '*Products/Release/BookmarkX' -type f | head -1)
[ -n "$BIN" ] || { echo "universal binary not found"; exit 1; }
MARKX_BIN="$BIN" ./scripts/build-app.sh >/dev/null
rm -f build/MarkX.zip
# Zipped under its earlier name: copies from before the rename look for exactly MarkX.zip with MarkX.app in it.
# It becomes SaveX.app the first time it runs (Rename.swift); get.sh puts it down under that name at once.
rm -rf build/zip; mkdir -p build/zip
ditto build/SaveX.app build/zip/MarkX.app
ditto -c -k --keepParent build/zip/MarkX.app build/MarkX.zip
rm -rf build/zip
echo "build/MarkX.zip ($(lipo -archs build/SaveX.app/Contents/MacOS/MarkX))"
