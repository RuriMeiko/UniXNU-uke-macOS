#!/bin/sh
# Run all host-side unit tests for the Pad 7 parallel optimization suite (Linux or macOS).
set -eu
DIR=$(CDPATH= cd -- "$(dirname -- "$0")" && pwd)
TMP=$(mktemp -d)
trap 'rm -rf "$TMP"' EXIT

echo "1/5 Display color calibration (ICC Tianma 0a / CSOT 0b)"
python3 "$DIR/color/test_pad7_icc.py"

echo "2/5 8 GB RAM & live sysctl tuning suite"
sh "$DIR/tune/test_pad7_tune.sh"

echo "3/5 Thermal-aware adaptive refresh & governor daemon policy"
cc -std=c11 -O2 -Wall -Wextra -Werror -o "$TMP/pad7_perf_host_test" "$DIR/perf/pad7_perf_host_test.c"
"$TMP/pad7_perf_host_test"

echo "4/5 4-channel Xiaomi DAX audio DSP core"
cc -std=c11 -O2 -Wall -Wextra -Werror -o "$TMP/uke_dax_dsp_test" "$DIR/audio-dsp/uke_dax_dsp.c" "$DIR/audio-dsp/uke_dax_dsp_test.c" -lm
"$TMP/uke_dax_dsp_test"

echo "5/5 Known-good snapshot & merge verification tooling"
sh "$DIR/host/test_pad7_snapshot.sh"

echo "ALL PAD7 OPTIMIZATION HOST TESTS PASSED"
