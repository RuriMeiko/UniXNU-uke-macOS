#!/bin/sh
# SPDX-License-Identifier: BSD-2-Clause-Patent
# install-sensors.sh: Verify and install uke-sensors.pack at /private/var/root/uke-sensors.pack
# so SM7675 ADSP sensor_pd (UkeSensorRpc.cpp) boots cleanly for auto-brightness, True Tone, and orientation.
#
# Usage:
#   install-sensors.sh [--dry-run] status
#   install-sensors.sh [--dry-run] install <path/to/uke-sensors.pack>
#   install-sensors.sh [--dry-run] remove
set -eu

DIR=$(CDPATH= cd -- "$(dirname -- "$0")" && pwd)
DST="/private/var/root/uke-sensors.pack"
DRY_RUN=0
while [ $# -gt 0 ]; do
  case "$1" in
    --dry-run|-n) DRY_RUN=1; shift ;;
    *) break ;;
  esac
done

run() {
  if [ "$DRY_RUN" = "1" ]; then
    printf '[dry-run] %s\n' "$*"
    return 0
  fi
  "$@"
}

require_root() {
  if [ "$DRY_RUN" = "0" ] && [ "$(id -u)" -ne 0 ]; then
    echo "install-sensors: must run as root (or pass --dry-run)" >&2
    exit 1
  fi
}

# In full with Python; the tablet has none (its /usr/bin/python3 only offers to install the developer tools), so there the start of the
# file and its length are checked, and the SHA-256 is printed to compare with the one verify_sensors_pack.py gives on the PC.
verify() {
  if [ "$(uname -s)" != Darwin ] || xcode-select -p >/dev/null 2>&1; then
    python3 "$DIR/verify_sensors_pack.py" "$1"
    return
  fi
  size=$(stat -f %z "$1")
  total=$(od -An -t u8 -j 16 -N 8 "$1" | tr -d ' ')
  [ "$(head -c 8 "$1")" = SSCPACK1 ] && [ "$total" = "$size" ] || { echo "install-sensors: $1 is not a whole sensor pack" >&2; exit 1; }
  echo "OK $(basename "$1"): $size B, sha256=$(shasum -a 256 "$1" | cut -c1-12).."
}

cmd="${1:-status}"
if [ $# -gt 0 ]; then shift; fi

case "$cmd" in
  status)
    if [ "$DRY_RUN" = "1" ]; then
      printf '[dry-run] status: checking %s\n' "$DST"
      exit 0
    fi
    if [ -f "$DST" ]; then
      echo "Installed: $DST ($(stat -f %z "$DST" 2>/dev/null || stat -c %s "$DST") bytes)"
      verify "$DST"
    else
      echo "Not installed: $DST (ADSP sensor_pd cannot serve registry files until installed)"
    fi
    ;;
  install)
    src="${1:-}"
    [ -n "$src" ] && [ -f "$src" ] || { echo "Usage: install-sensors.sh install <path/to/uke-sensors.pack>" >&2; exit 2; }
    require_root
    verify "$src"
    run mkdir -p /private/var/root
    run cp "$src" "$DST"
    run chown root:wheel "$DST"
    run chmod 600 "$DST"
    echo "Installed verified uke-sensors.pack to $DST (reboot Pad 7 for ADSP sensor_pd to load it)."
    ;;
  remove)
    require_root
    run rm -f "$DST"
    echo "Removed $DST"
    ;;
  *)
    echo "Usage: install-sensors.sh [--dry-run] <status|install <pack>|remove>" >&2
    exit 2
    ;;
esac
