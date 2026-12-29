#!/bin/sh
# Host unit tests for pad7-unlock.sh (zero mutation, temp fixture).
set -eu
DIR=$(CDPATH= cd -- "$(dirname -- "$0")" && pwd)
S="$DIR/pad7-unlock.sh"
T=$(mktemp -d)
trap 'rm -rf "$T"' EXIT
checks=0

sh -n "$S"
checks=$((checks + 1))

# Create mock OPDUnlock directory matching /work/uke-macos/apps/OPDUnlock
mkdir -p "$T/OPDUnlock/OPDUnlockPlugin.bundle"
for f in opd-unlockd opd-unlock-ctl org.unixnu.opd-unlockd.plist restore_authdb.sh; do
  : > "$T/OPDUnlock/$f"
done

out_inst=$(sh "$S" --dry-run install "$T/OPDUnlock")
printf '%s\n' "$out_inst" | grep -q 'idle_display.json = {"mode":0}'
printf '%s\n' "$out_inst" | grep -q 'OPDUnlockPlugin.bundle'
printf '%s\n' "$out_inst" | grep -q 'launchctl bootstrap system'
checks=$((checks + 3))

out_en=$(sh "$S" --dry-run enable)
printf '%s\n' "$out_en" | grep -q 'verify system/com.openssh.sshd is running'
printf '%s\n' "$out_en" | grep -q 'backup system.login.console'
printf '%s\n' "$out_en" | grep -q 'opd-unlock-ctl enable'
checks=$((checks + 3))

out_rb=$(sh "$S" --dry-run rollback)
printf '%s\n' "$out_rb" | grep -q 'restore_authdb.sh'
checks=$((checks + 1))

# Missing files must fail cleanly
mkdir -p "$T/incomplete"
if sh "$S" --dry-run install "$T/incomplete" >/dev/null 2>&1; then
  echo "FAIL: accepted incomplete OPDUnlock dir" >&2; exit 1
fi
checks=$((checks + 1))

echo "PASS pad7-unlock host tests: $checks checks"
