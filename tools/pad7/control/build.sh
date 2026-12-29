#!/bin/sh
# Build Pad7Control.app and the tools it uses on macOS (arm64, Xcode clang).
set -eu
DIR=$(CDPATH= cd -- "$(dirname -- "$0")" && pwd)
PAD7=$(CDPATH= cd -- "$DIR/.." && pwd)
OUT="${1:-$DIR/build}"
APP="$OUT/Pad7Control.app"

mkdir -p "$APP/Contents/MacOS" "$OUT/bin"

clang -arch arm64 -mmacosx-version-min=26.0 -O2 -Wall -Wextra -fobjc-arc \
  -o "$APP/Contents/MacOS/Pad7Control" "$DIR/Pad7Control.m" -framework Cocoa -framework CoreAudio

cat > "$APP/Contents/Info.plist" <<'EOF'
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0"><dict>
  <key>CFBundleIdentifier</key><string>org.unixnu.Pad7Control</string>
  <key>CFBundleName</key><string>Pad7Control</string>
  <key>CFBundleExecutable</key><string>Pad7Control</string>
  <key>CFBundleVersion</key><string>1</string>
  <key>CFBundleShortVersionString</key><string>1.0</string>
  <key>LSUIElement</key><true/>
</dict></plist>
EOF
codesign --force --sign - --identifier org.unixnu.Pad7Control "$APP"

clang -arch arm64 -mmacosx-version-min=26.0 -O2 -Wall -Wextra \
  -o "$OUT/bin/pad7-perfd" "$PAD7/perf/pad7-perfd.c" \
  -framework CoreFoundation -framework IOKit -framework CoreGraphics
codesign --force --sign - --identifier org.unixnu.pad7-perfd "$OUT/bin/pad7-perfd"

clang -arch arm64 -mmacosx-version-min=26.0 -O2 -Wall -Wextra -fobjc-arc \
  -o "$OUT/bin/pad7-set-icc" "$PAD7/color/pad7-set-icc.m" \
  -framework Foundation -framework ApplicationServices -framework CoreGraphics
codesign --force --sign - --identifier org.unixnu.pad7-set-icc "$OUT/bin/pad7-set-icc"

clang -arch arm64 -mmacosx-version-min=26.0 -O2 -Wall -Wextra -fobjc-arc \
  -o "$OUT/bin/pad7-wallpaper" "$DIR/pad7-wallpaper.m" -framework AppKit
codesign --force --sign - --identifier org.unixnu.pad7-wallpaper "$OUT/bin/pad7-wallpaper"

clang -arch arm64 -mmacosx-version-min=26.0 -O2 -Wall -Wextra \
  -o "$OUT/bin/pad7-sound" "$PAD7/audio-dsp/pad7-sound.c" \
  -framework CoreAudio -framework AudioToolbox -framework CoreFoundation
codesign --force --sign - --identifier org.unixnu.pad7-sound "$OUT/bin/pad7-sound"

echo "Built Pad7Control.app, pad7-perfd, pad7-set-icc, pad7-wallpaper, pad7-sound in $OUT"
