#!/bin/bash
# Builds MarkX for Apple Silicon and Intel and zips it for a GitHub release: build/MarkX.zip
# Publish with:  gh release create vX.Y build/MarkX.zip
set -euo pipefail
cd "$(dirname "$0")/.."

swift build -c release --arch arm64 --arch x86_64
BIN=$(find .build -path '*Products/Release/BookmarkX' -type f | head -1)
[ -n "$BIN" ] || { echo "universal binary not found"; exit 1; }
MARKX_BIN="$BIN" ./scripts/build-app.sh >/dev/null
rm -f build/MarkX.zip
ditto -c -k --keepParent build/MarkX.app build/MarkX.zip
echo "build/MarkX.zip ($(lipo -archs build/MarkX.app/Contents/MacOS/MarkX))"
