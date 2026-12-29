#!/bin/sh
# Install Xiaomi Pad 7 QDCM-calibrated ICC profiles on macOS and apply Tianma 0a (or CSOT 0b).
# Reversible: run `install-color.sh reset` to restore macOS default profile.
# `files` only copies the profiles and the tool (as root); `use 0a|0b|p3` only chooses one (as the user at the screen).
set -e
DIR=$(CDPATH= cd -- "$(dirname -- "$0")" && pwd)
DST=/Library/ColorSync/Profiles
BIN=/usr/local/bin/pad7-set-icc

DO=all
case "${1:-0a}" in files|use) DO=$1; shift ;; esac
case "${1:-0a}" in
  0a) PROFILE="$DST/XiaomiPad7-Tianma-0a.icc" ;;
  0b) PROFILE="$DST/XiaomiPad7-CSOT-0b.icc" ;;
  p3) PROFILE="/System/Library/ColorSync/Profiles/Display P3.icc" ;;
  reset)
    [ -x "$BIN" ] && exec "$BIN" reset
    echo "pad7-set-icc not installed at $BIN"; exit 1 ;;
  status)
    [ -x "$BIN" ] && exec "$BIN" status
    echo "pad7-set-icc not installed at $BIN"; exit 1 ;;
  *) echo "Usage: $0 [0a | 0b | p3 | reset | status]"; exit 2 ;;
esac

[ "$DO" = use ] && exec "$BIN" set "$PROFILE"
mkdir -p "$DST" /usr/local/bin
if [ -f "$DIR/profiles/XiaomiPad7-Tianma-0a.icc" ]; then
  cp "$DIR/profiles/XiaomiPad7-"*.icc "$DST/"
  chown root:wheel "$DST/XiaomiPad7-"*.icc
  chmod 644 "$DST/XiaomiPad7-"*.icc
fi
if [ -f "$DIR/pad7-set-icc" ]; then
  cp "$DIR/pad7-set-icc" "$BIN"
  chown root:wheel "$BIN"
  chmod 755 "$BIN"
fi
[ -x "$BIN" ] || { echo "Build pad7-set-icc on macOS first (see header of pad7-set-icc.m)"; exit 1; }
[ "$DO" = files ] && exit 0
exec "$BIN" set "$PROFILE"
