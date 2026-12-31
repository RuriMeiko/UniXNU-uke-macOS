#!/bin/sh
# SPDX-License-Identifier: BSD-2-Clause-Patent
# pad7-tune.sh: Reversible 8 GB RAM, thermal/smoothness profile, and live sysctl tool for Xiaomi Pad 7 (SM7675 / macOS 27).
# Usage:
#   pad7-tune.sh [--dry-run] status
#   pad7-tune.sh [--dry-run] mode <auto|cool|balanced|max>
#   pad7-tune.sh [--dry-run] profile <cool|balanced|max>
#   pad7-tune.sh [--dry-run] cct <0|3000..8000>
#   pad7-tune.sh [--dry-run] lean-8gb <apply|revert|status>
#   pad7-tune.sh [--dry-run] silicon-daemons <install|uninstall|status>
#   pad7-tune.sh [--dry-run] wallpaper <static [image-path]|dynamic>
#   pad7-tune.sh [--dry-run] fastboot [--reboot]
set -eu
# Runs as root without a password (/etc/sudoers.d/pad7-control): the caller must not choose which commands it finds.
PATH=/usr/bin:/bin:/usr/sbin:/sbin; export PATH
SCRIPT_DIR=$(CDPATH= cd -- "$(dirname -- "$0")" && pwd)

DRY_RUN=0
while [ $# -gt 0 ]; do
  case "$1" in
    --dry-run|-n) DRY_RUN=1; shift ;;
    *) break ;;
  esac
done

STATE_DIR=/var/db/pad7-tune
LEAN_DAEMONS="
com.apple.netbiosd
com.apple.spindump
com.apple.tailspind
com.apple.ReportCrash.Root
com.apple.SubmitDiagInfo
com.apple.analyticsd
com.apple.osanalyticshelper
com.apple.osanalytics.osanalyticshelper
com.apple.audioanalyticsd
com.apple.wifianalyticsd
com.apple.diagnosticd
com.apple.DiagnosticReportCleanUp
com.apple.symptomsd
com.apple.symptomsd-diag
com.apple.triald.system
com.apple.coreduetd
com.apple.metadata.mds
com.apple.metadata.mds.index
com.apple.metadata.mds.scan
com.apple.metadata.mds.spindump
"
LEAN_USER_AGENTS="
com.apple.photoanalysisd
com.apple.mediaanalysisd
com.apple.duetexpertd
com.apple.suggestd
com.apple.siriknowledged
com.apple.siriactionsd
com.apple.siriinferenced
com.apple.sirittsd
com.apple.Siri.agent
com.apple.assistantd
com.apple.assistant_service
com.apple.intelligenceflowd
com.apple.intelligencecontextd
com.apple.intelligencetasksd
com.apple.spotlightknowledged
com.apple.spotlightknowledged.updater
com.apple.corespotlightd
com.apple.biomesyncd
com.apple.triald
com.apple.knowledge-agent
com.apple.parsecd
com.apple.parsec-fbf
com.apple.inputanalyticsd
com.apple.helpd
com.apple.ReportCrash
com.apple.tipsd
"

run() {
  if [ "$DRY_RUN" = "1" ]; then
    printf '[dry-run] %s\n' "$*"
    return 0
  fi
  "$@"
}

set_sysctl() {
  key="$1"; val="$2"
  if [ "$DRY_RUN" = "1" ]; then
    printf '[dry-run] sysctl -w %s=%s\n' "$key" "$val"
    return 0
  fi
  if sysctl -n "$key" >/dev/null 2>&1; then
    sysctl -w "$key=$val"
  else
    printf 'skip (unavailable): %s\n' "$key" >&2
  fi
}

require_root() {
  if [ "$DRY_RUN" = "0" ] && [ "$(id -u)" -ne 0 ]; then
    echo "pad7-tune: must run as root (or pass --dry-run)" >&2
    exit 1
  fi
}

cmd_status() {
  if [ "$DRY_RUN" = "1" ]; then
    printf '[dry-run] status: reading SM7675 sysctls, memory pressure, and daemon states\n'
    return 0
  fi
  echo "=== Xiaomi Pad 7 Live Status ==="
  for k in \
    kern.unixnu_gpu_dcvs \
    kern.unixnu_cpu_sched \
    kern.unixnu_sched_place \
    kern.unixnu_cpu_touch_ms \
    kern.unixnu_cpu_frame_ms \
    kern.unixnu_cpu_frame_pct \
    kern.unixnu_cpu_hold_ms \
    kern.unixnu_cpu_cap_pct \
    kern.unixnu_cpu_eco \
    kern.unixnu_gpu_eco \
    kern.unixnu_panel_hz \
    kern.unixnu_dpu9_cct \
    kern.unixnu_dpu9_truetone \
    kern.unixnu_screen_off \
    kern.unixnu_ufs_spin \
    hw.unixnu_dpu_ubwc_scanout
  do
    v=$(sysctl -n "$k" 2>/dev/null || echo "n/a")
    printf '%-28s = %s\n' "$k" "$v"
  done
  if [ -f "$STATE_DIR/profile" ]; then
    printf '%-28s = %s\n' "pad7.profile" "$(cat "$STATE_DIR/profile")"
  fi
  if command -v pmset >/dev/null 2>&1; then
    echo "--- Battery ---"
    pmset -g batt | sed 's/^/  /'
  fi
  if command -v memory_pressure >/dev/null 2>&1; then
    echo "--- Memory ---"
    memory_pressure | grep -E 'free percentage|Pages|System-wide' | head -6 | sed 's/^/  /'
  fi
}

cmd_profile() {
  mode="${1:-}"
  case "$mode" in
    cool)
      # Cool & battery-friendly: 120 Hz, SM7675 X4 parked, GPU/CPU eco, 70% A720/X4 cap
      hz=120; touch_ms=120; frame_ms=40; frame_pct=45; hold_ms=40; cap_pct=70; cpu_eco=1; gpu_eco=1; place=123
      ;;
    balanced)
      # Daily driver default: 120 Hz, snappy touch boost, 85% ceiling
      hz=120; touch_ms=260; frame_ms=90; frame_pct=65; hold_ms=90; cap_pct=85; cpu_eco=0; gpu_eco=0; place=123
      ;;
    max)
      # Maximum smoothness: 144 Hz, full touch/frame boost, full clocks
      hz=144; touch_ms=900; frame_ms=250; frame_pct=95; hold_ms=400; cap_pct=100; cpu_eco=0; gpu_eco=0; place=123
      ;;
    *)
      echo "Usage: pad7-tune.sh profile <cool|balanced|max>" >&2
      exit 2
      ;;
  esac
  require_root
  set_sysctl kern.unixnu_sched_place "$place"
  set_sysctl kern.unixnu_cpu_touch_ms "$touch_ms"
  set_sysctl kern.unixnu_cpu_frame_ms "$frame_ms"
  set_sysctl kern.unixnu_cpu_frame_pct "$frame_pct"
  set_sysctl kern.unixnu_cpu_hold_ms "$hold_ms"
  set_sysctl kern.unixnu_cpu_cap_pct "$cap_pct"
  set_sysctl kern.unixnu_cpu_eco "$cpu_eco"
  set_sysctl kern.unixnu_gpu_eco "$gpu_eco"
  set_sysctl kern.unixnu_panel_hz "$hz"
  if [ "$DRY_RUN" = "0" ]; then
    mkdir -p "$STATE_DIR"
    printf '%s\n' "$mode" > "$STATE_DIR/profile"
  else
    printf '[dry-run] save profile=%s to %s/profile\n' "$mode" "$STATE_DIR"
  fi
}

console_uid() {
  if [ "$DRY_RUN" = "1" ]; then echo 501; return 0; fi
  stat -f %u /dev/console 2>/dev/null || echo 0
}

cmd_lean_8gb() {
  act="${1:-status}"
  deep=0
  if [ "${2:-}" = "--deep" ]; then deep=1; fi
  case "$act" in
    apply)
      require_root
      run tailspin disable
      for d in $LEAN_DAEMONS; do
        run launchctl disable "system/$d"
        run launchctl bootout "system/$d" || true
      done
      if [ "$deep" = "1" ]; then
        u_uid=$(console_uid)
        if [ "$u_uid" -ge 500 ] 2>/dev/null; then
          for a in $LEAN_USER_AGENTS; do
            run launchctl disable "gui/$u_uid/$a"
            run launchctl bootout "gui/$u_uid/$a" || true
          done
        fi
      fi
      # Keep Spotlight from burning CPU indexing non-user system paths if mdutil exists
      run mdutil -i off /Volumes/AppCryptex || true
      if [ "$DRY_RUN" = "0" ]; then
        mkdir -p "$STATE_DIR"
        date '+%Y-%m-%d %H:%M:%S' > "$STATE_DIR/lean-8gb.applied"
      else
        printf '[dry-run] record lean-8gb state in %s/lean-8gb.applied\n' "$STATE_DIR"
      fi
      ;;
    revert)
      require_root
      run tailspin enable
      for d in $LEAN_DAEMONS; do
        run launchctl enable "system/$d"
      done
      u_uid=$(console_uid)
      if [ "$u_uid" -ge 500 ] 2>/dev/null; then
        for a in $LEAN_USER_AGENTS; do
          run launchctl enable "gui/$u_uid/$a"
        done
      fi
      if [ "$DRY_RUN" = "0" ]; then
        rm -f "$STATE_DIR/lean-8gb.applied"
      else
        printf '[dry-run] remove %s/lean-8gb.applied\n' "$STATE_DIR"
      fi
      ;;
    status)
      if [ "$DRY_RUN" = "1" ]; then
        printf '[dry-run] lean-8gb status\n'
        return 0
      fi
      if [ -f "$STATE_DIR/lean-8gb.applied" ]; then
        echo "lean-8gb: applied ($(cat "$STATE_DIR/lean-8gb.applied"))"
      else
        echo "lean-8gb: not applied"
      fi
      for d in $LEAN_DAEMONS; do
        st=$(launchctl print-disabled system 2>/dev/null | grep "\"$d\"" || echo "  \"$d\" => enabled (default)")
        printf '%s\n' "$st"
      done
      ;;
    *)
      echo "Usage: pad7-tune.sh lean-8gb <apply|revert|status>" >&2
      exit 2
      ;;
  esac
}

perfd_runs() { [ "$DRY_RUN" = "0" ] && launchctl print system/org.unixnu.pad7-perfd >/dev/null 2>&1; }
# The file keeps its owner: the user at the screen, whose menu bar app writes it too.
save_choice() {
  if [ "$DRY_RUN" = "0" ]; then
    mkdir -p "$STATE_DIR"
    printf '%s\n' "$2" > "$STATE_DIR/$1"
    chmod 644 "$STATE_DIR/$1"
  else
    printf '[dry-run] write %s=%s to %s/%s\n' "$1" "$2" "$STATE_DIR" "$1"
  fi
}

cmd_mode() {
  mode="${1:-}"
  case "$mode" in
    auto|cool|balanced|max) ;;
    *) echo "Usage: pad7-tune.sh mode <auto|cool|balanced|max>" >&2; exit 2 ;;
  esac
  require_root
  save_choice perf-mode "$mode"
  # pad7-perfd takes the choice up within two seconds; a profile set here would only fight with it.
  if perfd_runs; then return 0; fi
  if [ "$mode" = "auto" ]; then
    cmd_profile balanced
  else
    cmd_profile "$mode"
  fi
}

cmd_cct() {
  k="${1:-}"
  case "$k" in ''|*[!0-9]*) echo "Usage: pad7-tune.sh cct <0|3000..8000>" >&2; exit 2 ;; esac
  if [ "$k" -ne 0 ] && { [ "$k" -lt 3000 ] || [ "$k" -gt 8000 ]; }; then
    echo "pad7-tune: cct must be 0 (bypass) or 3000..8000 K" >&2
    exit 2
  fi
  require_root
  save_choice cct "$k"   # what pad7-perfd keeps the display at
  set_sysctl kern.unixnu_dpu9_cct "$k"
}

cmd_wallpaper() {
  mode="${1:-}"
  case "$mode" in
    static|dynamic)
      # A still picture saves ~4-5 CPU cores when HW video decode is off. macOS has no switch that pauses a moving wallpaper, and
      # System Events would ask for a permission; the tool sets the picture itself and keeps the earlier choice for "dynamic".
      [ "$(id -u)" -ne 0 ] || [ "$DRY_RUN" = "1" ] || { echo "pad7-tune: wallpaper is the user's: run it without sudo" >&2; exit 1; }
      shift
      run /usr/local/bin/pad7-wallpaper "$mode" ${1:+"$1"}
      ;;
    *)
      echo "Usage: pad7-tune.sh wallpaper <static [image-path]|dynamic>" >&2
      exit 2
      ;;
  esac
}

cmd_silicon_daemons() {
  act="${1:-status}"
  L_SIL=org.unixnu.pad7-silicon-tune
  L_SHD=org.unixnu.shader-cache-sync
  P_SIL="/Library/LaunchDaemons/$L_SIL.plist"
  P_SHD="/Library/LaunchDaemons/$L_SHD.plist"
  BIN_SHD="/usr/local/libexec/pad7-shader-sync.sh"
  case "$act" in
    install)
      require_root
      set_sysctl kern.unixnu_ufs_spin 35
      set_sysctl vm.shared_region_unnest_logging 0
      # Disable IPv4 DHCP on USB NCM en1 (IPv6 link-local fe80:: stays active) to stop configd bpf0/DHCP spin
      run networksetup -setv4off "Ethernet Adapter (en1)" || true
      run mkdir -p /usr/local/libexec /Library/LaunchDaemons
      run cp "$SCRIPT_DIR/pad7-shader-sync.sh" "$BIN_SHD"
      run chown root:wheel "$BIN_SHD"
      run chmod 755 "$BIN_SHD"
      run cp "$SCRIPT_DIR/$L_SIL.plist" "$P_SIL"
      run cp "$SCRIPT_DIR/$L_SHD.plist" "$P_SHD"
      run chown root:wheel "$P_SIL" "$P_SHD"
      run chmod 644 "$P_SIL" "$P_SHD"
      run launchctl bootout "system/$L_SIL" || true
      run launchctl bootout "system/$L_SHD" || true
      run launchctl bootstrap system "$P_SIL" || true
      run launchctl bootstrap system "$P_SHD" || true
      ;;
    uninstall)
      require_root
      run launchctl bootout "system/$L_SIL" || true
      run launchctl bootout "system/$L_SHD" || true
      run rm -f "$P_SIL" "$P_SHD" "$BIN_SHD"
      set_sysctl kern.unixnu_ufs_spin 0
      ;;
    status)
      if [ "$DRY_RUN" = "1" ]; then
        printf '[dry-run] silicon-daemons status (%s, %s)\n' "$L_SIL" "$L_SHD"
        return 0
      fi
      printf 'kern.unixnu_ufs_spin = %s\n' "$(sysctl -n kern.unixnu_ufs_spin 2>/dev/null || echo n/a)"
      for lbl in "$L_SIL" "$L_SHD"; do
        if launchctl print "system/$lbl" >/dev/null 2>&1; then
          printf '%s: loaded\n' "$lbl"
        else
          printf '%s: not loaded\n' "$lbl"
        fi
      done
      ;;
    *)
      echo "Usage: pad7-tune.sh silicon-daemons <install|uninstall|status>" >&2
      exit 2
      ;;
  esac
}

cmd_fastboot() {
  do_reboot=0
  if [ "${1:-}" = "--reboot" ]; then do_reboot=1; fi
  require_root
  set_sysctl kern.unixnu_next_boot 1
  if [ "$do_reboot" = "1" ]; then
    run shutdown -r now
  else
    echo "Fastboot armed for next restart (pass --reboot to restart immediately)."
  fi
}

cmd="${1:-status}"
if [ $# -gt 0 ]; then shift; fi
case "$cmd" in
  status)    cmd_status "$@" ;;
  mode)      cmd_mode "$@" ;;
  profile)   cmd_profile "$@" ;;
  cct)       cmd_cct "$@" ;;
  lean-8gb)        cmd_lean_8gb "$@" ;;
  silicon-daemons) cmd_silicon_daemons "$@" ;;
  wallpaper)       cmd_wallpaper "$@" ;;
  fastboot)        cmd_fastboot "$@" ;;
  -h|--help|help)
    sed -n '3,13p' "$0"
    ;;
  *)
    echo "Unknown command: $cmd" >&2
    sed -n '3,13p' "$0" >&2
    exit 2
    ;;
esac
