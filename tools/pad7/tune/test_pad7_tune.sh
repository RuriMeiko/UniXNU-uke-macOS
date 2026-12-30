#!/bin/sh
# Host unit tests for pad7-tune.sh (runs on Linux without touching the tablet).
set -eu
DIR=$(CDPATH= cd -- "$(dirname -- "$0")" && pwd)
S="$DIR/pad7-tune.sh"
checks=0

sh -n "$S"
checks=$((checks + 1))

for p in cool balanced max; do
  out=$(sh "$S" --dry-run profile "$p")
  printf '%s\n' "$out" | grep -q "kern.unixnu_cpu_touch_ms="
  printf '%s\n' "$out" | grep -q "kern.unixnu_panel_hz="
  printf '%s\n' "$out" | grep -q "kern.unixnu_sched_place=123"
  checks=$((checks + 3))
done

# Verify max sets 144 Hz and cool sets 120 Hz
sh "$S" --dry-run profile max | grep -q "kern.unixnu_panel_hz=144"
sh "$S" --dry-run profile cool | grep -q "kern.unixnu_panel_hz=120"
checks=$((checks + 2))

# Verify lean-8gb apply (--deep) and revert are symmetric
out_apply=$(sh "$S" --dry-run lean-8gb apply --deep)
out_revert=$(sh "$S" --dry-run lean-8gb revert)
printf '%s\n' "$out_apply" | grep -q "tailspin disable"
printf '%s\n' "$out_revert" | grep -q "tailspin enable"
printf '%s\n' "$out_apply" | grep -q "launchctl disable system/com.apple.netbiosd"
printf '%s\n' "$out_revert" | grep -q "launchctl enable system/com.apple.netbiosd"
printf '%s\n' "$out_apply" | grep -q "com.apple.photoanalysisd"
printf '%s\n' "$out_revert" | grep -q "com.apple.photoanalysisd"
printf '%s\n' "$out_apply" | grep -q "com.apple.intelligenceflowd"
printf '%s\n' "$out_revert" | grep -q "com.apple.intelligenceflowd"
checks=$((checks + 8))

# Verify silicon-daemons install/uninstall and shader-sync syntax
sh -n "$DIR/pad7-shader-sync.sh"
out_sd_in=$(sh "$S" --dry-run silicon-daemons install)
out_sd_un=$(sh "$S" --dry-run silicon-daemons uninstall)
printf '%s\n' "$out_sd_in" | grep -q "kern.unixnu_ufs_spin=35"
printf '%s\n' "$out_sd_in" | grep -q "org.unixnu.pad7-silicon-tune.plist"
printf '%s\n' "$out_sd_in" | grep -q "org.unixnu.shader-cache-sync.plist"
printf '%s\n' "$out_sd_un" | grep -q "kern.unixnu_ufs_spin=0"
checks=$((checks + 5))

# Verify wallpaper static/dynamic
sh "$S" --dry-run wallpaper static | grep -q "pad7-wallpaper static$"
sh "$S" --dry-run wallpaper static "/tmp/a b.png" | grep -q "pad7-wallpaper static /tmp/a b.png$"
sh "$S" --dry-run wallpaper dynamic | grep -q "pad7-wallpaper dynamic$"
checks=$((checks + 3))

# Verify mode and cct subcommands
sh "$S" --dry-run mode auto | grep -q "write perf-mode=auto"
sh "$S" --dry-run mode max | grep -q "kern.unixnu_panel_hz=144"
sh "$S" --dry-run cct 5000 | grep -q "kern.unixnu_dpu9_cct=5000"
sh "$S" --dry-run cct 0 | grep -q "kern.unixnu_dpu9_cct=0"
sh "$S" --dry-run cct 5000 | grep -q "write cct=5000"
rc=0; sh "$S" --dry-run cct 1000 >/dev/null 2>&1 || rc=$?
[ "$rc" = "2" ]
checks=$((checks + 6))

# It runs as root without a password: a sysctl or launchctl put in front of PATH by the caller must not be found
T=$(mktemp -d); trap 'rm -rf "$T"' EXIT
for c in sysctl launchctl id mkdir printf date sed; do printf '#!/bin/sh\necho HIJACKED %s\n' "$c" > "$T/$c"; chmod 755 "$T/$c"; done
out_path=$(PATH="$T:$PATH" /bin/sh "$S" --dry-run mode max; PATH="$T:$PATH" /bin/sh "$S" --dry-run lean-8gb apply --deep; PATH="$T:$PATH" /bin/sh "$S" help)
case "$out_path" in *HIJACKED*) echo "FAIL: commands come from the caller's PATH" >&2; exit 1 ;; esac
checks=$((checks + 1))

# Verify fastboot arms without rebooting unless --reboot is passed
out_fb=$(sh "$S" --dry-run fastboot)
printf '%s\n' "$out_fb" | grep -q "kern.unixnu_next_boot=1"
if printf '%s\n' "$out_fb" | grep -q "shutdown -r"; then
  echo "FAIL: fastboot rebooted without --reboot" >&2; exit 1
fi
sh "$S" --dry-run fastboot --reboot | grep -q "shutdown -r now"
checks=$((checks + 3))

# Verify invalid args fail with exit code 2
rc=0; sh "$S" --dry-run profile bogus >/dev/null 2>&1 || rc=$?
[ "$rc" = "2" ]
checks=$((checks + 1))

echo "PASS pad7-tune host tests: $checks checks"
