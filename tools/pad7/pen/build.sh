#!/bin/bash
set -euo pipefail
DIR=$(cd "$(dirname "$0")" && pwd)
OUT=${1:-"$DIR/build"}
mkdir -p "$OUT"
clang -O2 -Wall -Wextra -Werror -arch arm64 -mmacosx-version-min=15.0 \
  -c "$DIR/piano/piano-pen-frame.c" -o "$OUT/piano-pen-frame.o"
clang++ -O2 -std=c++20 -Wall -Wextra -Werror -arch arm64 -mmacosx-version-min=15.0 \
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
