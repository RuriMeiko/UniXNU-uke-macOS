#!/bin/sh
# Run all host-side unit tests for the Pad 7 parallel optimization suite (Linux or macOS).
set -eu
DIR=$(CDPATH= cd -- "$(dirname -- "$0")" && pwd)
TMP=$(mktemp -d)
trap 'rm -rf "$TMP"' EXIT

echo "1/7 Display color calibration (ICC Tianma 0a / CSOT 0b)"
python3 "$DIR/color/test_pad7_icc.py"

echo "2/7 8 GB RAM, static wallpaper & live sysctl tuning suite"
sh "$DIR/tune/test_pad7_tune.sh"

echo "3/7 Thermal-aware adaptive refresh & governor daemon policy"
cc -std=c11 -O2 -Wall -Wextra -Werror -o "$TMP/pad7_perf_host_test" "$DIR/perf/pad7_perf_host_test.c"
"$TMP/pad7_perf_host_test"

echo "4/7 4-channel Xiaomi DAX audio DSP core"
cc -std=c11 -O2 -Wall -Wextra -Werror -o "$TMP/uke_dax_dsp_test" "$DIR/audio-dsp/uke_dax_dsp.c" "$DIR/audio-dsp/uke_dax_dsp_test.c" -lm
"$TMP/uke_dax_dsp_test"

echo "5/7 11.2\" Touch UX & HiDPI 1:1 (1600x1068@2x) display override"
python3 "$DIR/ux/test_pad7_ux.py"

echo "6/7 OPPO OPDUnlock (PIN / Pattern lock screen) safe Pad 7 wrapper"
sh "$DIR/unlock/test_pad7_unlock.sh"

echo "7/7 ADSP uke-sensors.pack (SSCPACK1) & snapshot/merge tooling"
python3 "$DIR/sensors/test_sensors_pack.py"
sh "$DIR/host/test_pad7_snapshot.sh"

echo "ALL 7 PAD7 OPTIMIZATION HOST TEST SUITES PASSED"
