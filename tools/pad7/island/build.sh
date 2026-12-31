#!/bin/bash
set -euo pipefail
DIR=$(cd "$(dirname "$0")" && pwd)
OUT=${1:-"$DIR/build"}
APP="$OUT/Pad7Island.app"
rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS"
clang -fobjc-arc -O2 -Wall -Wextra -Werror \
  -arch arm64 -mmacosx-version-min=15.0 \
  "$DIR/Pad7Island.m" \
  -framework Cocoa -framework QuartzCore -framework IOKit -framework CoreFoundation \
  -o "$APP/Contents/MacOS/Pad7Island"
cp "$DIR/Info.plist" "$APP/Contents/Info.plist"
codesign --force --sign - --identifier org.unixnu.Pad7Island "$APP"
echo "Built $APP ($(stat -f%z "$APP/Contents/MacOS/Pad7Island" 2>/dev/null || stat -c%s "$APP/Contents/MacOS/Pad7Island") B)"
