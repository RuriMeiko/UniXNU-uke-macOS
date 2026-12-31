#!/bin/bash
set -euo pipefail
DIR=$(cd "$(dirname "$0")" && pwd)
OUT=${1:-"$DIR/build"}
mkdir -p "$OUT"

# 1. Build pad7-pen-hover (root LaunchDaemon, Novatek SPI -> HID Digitizer)
clang -O2 -Wall -Wextra -Werror -arch arm64 -mmacosx-version-min=14.0 \
  -c "$DIR/piano/piano-pen-frame.c" -o "$OUT/piano-pen-frame.o"
clang++ -O2 -std=c++20 -Wall -Wextra -Werror -arch arm64 -mmacosx-version-min=14.0 \
  -I "$DIR/piano" -I "$DIR/../../../package" \
  "$DIR/pad7-pen-hover.cpp" \
  "$DIR/piano/piano-pen-core.cpp" \
  "$DIR/piano/piano-pen-decoder.cpp" \
  "$OUT/piano-pen-frame.o" \
  -framework IOKit -framework CoreFoundation \
  -o "$OUT/pad7-pen-hover"
codesign --force --sign - --identifier org.unixnu.pad7-pen-hover "$OUT/pad7-pen-hover"
cp "$DIR/calibration-uke.ini" "$OUT/calibration-uke.ini"
echo "Built $OUT/pad7-pen-hover ($(stat -f%z "$OUT/pad7-pen-hover" 2>/dev/null || stat -c%s "$OUT/pad7-pen-hover") B)"

# 2. Build Pad7PenRadio.app (user Aqua LaunchAgent with Info.plist for macOS Bluetooth TCC)
APP="$OUT/Pad7PenRadio.app"
rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS"
clang -O2 -Wall -Wextra -Werror -arch arm64 -mmacosx-version-min=14.0 \
  -c "$DIR/UkePenRadioProtocol.c" -o "$OUT/UkePenRadioProtocol.o"
clang++ -fobjc-arc -O2 -Wall -Wextra -Werror -arch arm64 -mmacosx-version-min=14.0 \
  -I "$DIR" -I "$DIR/../../../package" \
  "$DIR/pad7-pen-radio.mm" \
  "$OUT/UkePenRadioProtocol.o" \
  -framework AppKit -framework CoreBluetooth -framework Foundation -framework IOKit \
  -o "$APP/Contents/MacOS/Pad7PenRadio"
cp "$DIR/Info.plist" "$APP/Contents/Info.plist"
codesign --force --sign - --identifier org.unixnu.Pad7PenRadio \
  --requirements '=designated => identifier "org.unixnu.Pad7PenRadio"' "$APP"
echo "Built $APP ($(stat -f%z "$APP/Contents/MacOS/Pad7PenRadio" 2>/dev/null || stat -c%s "$APP/Contents/MacOS/Pad7PenRadio") B)"
