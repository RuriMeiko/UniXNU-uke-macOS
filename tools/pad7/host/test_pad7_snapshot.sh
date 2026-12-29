#!/bin/sh
# Host tests for pad7-snapshot.sh (runs in temp dir, never touches /work or device).
set -eu
DIR=$(CDPATH= cd -- "$(dirname -- "$0")" && pwd)
S="$DIR/pad7-snapshot.sh"
T=$(mktemp -d)
trap 'rm -rf "$T"' EXIT
checks=0

sh -n "$S"
checks=$((checks + 1))

printf 'mock-vendor-boot-payload-1234' > "$T/vendor_boot.img"
sh "$S" --dir "$T/snaps" save stable-v1 "$T/vendor_boot.img" "QcomIris + WiFi good" >/dev/null
checks=$((checks + 1))

sh "$S" --dir "$T/snaps" list | grep -q "stable-v1"
sh "$S" --dir "$T/snaps" list | grep -q "QcomIris + WiFi good"
checks=$((checks + 2))

sh "$S" --dir "$T/snaps" verify stable-v1 >/dev/null
checks=$((checks + 1))

# Corrupt the image and ensure verify catches it
printf 'corrupt' >> "$T/snaps/stable-v1/vendor_boot.img"
if sh "$S" --dir "$T/snaps" verify stable-v1 >/dev/null 2>&1; then
  echo "FAIL: verify did not catch corruption" >&2; exit 1
fi
checks=$((checks + 1))

# Duplicate label must be refused
if sh "$S" --dir "$T/snaps" save stable-v1 "$T/vendor_boot.img" >/dev/null 2>&1; then
  echo "FAIL: duplicate snapshot label allowed" >&2; exit 1
fi
checks=$((checks + 1))

echo "PASS pad7-snapshot host tests: $checks checks"
