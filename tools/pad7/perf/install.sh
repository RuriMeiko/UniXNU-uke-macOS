#!/bin/sh
# Install or uninstall pad7-perfd on Xiaomi Pad 7 (runs as root on macOS).
set -e
DIR=$(CDPATH= cd -- "$(dirname -- "$0")" && pwd)
L=org.unixnu.pad7-perfd
P=/Library/LaunchDaemons/$L.plist
BIN=/usr/local/libexec/pad7-perfd

if [ "${1:-}" = "uninstall" ]; then
  launchctl bootout system/$L 2>/dev/null || true
  rm -f "$P" "$BIN" /tmp/pad7_perf_state.json
  echo "Uninstalled $L"
  exit 0
fi

[ -x "$DIR/pad7-perfd" ] || { echo "Build pad7-perfd on macOS first (see header of pad7-perfd.c)" >&2; exit 1; }
launchctl bootout system/$L 2>/dev/null || true
mkdir -p /usr/local/libexec /var/db/pad7-tune
cp "$DIR/pad7-perfd" "$BIN"
chown root:wheel "$BIN"; chmod 755 "$BIN"
cp "$DIR/$L.plist" "$P"
chown root:wheel "$P"; chmod 644 "$P"
[ -f /var/db/pad7-tune/perf-mode ] || printf 'auto\n' > /var/db/pad7-tune/perf-mode
launchctl bootstrap system "$P"
launchctl print system/$L | grep -E 'state|pid|last exit' || true
