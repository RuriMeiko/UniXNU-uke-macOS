#!/bin/sh
# SPDX-License-Identifier: BSD-2-Clause-Patent
# pad7-touch-ux.sh: Reversible 11.2" Xiaomi Pad 7 (3200x2136) Touch UX & HiDPI override helper.
# Zero SSV modification; all overrides live on the Data volume (/Library/Displays/... and user defaults).
#
# Usage:
#   pad7-touch-ux.sh [--dry-run] status
#   pad7-touch-ux.sh [--dry-run] apply [--stage-manager] [--dock-size N] [--dock-autohide]
#   pad7-touch-ux.sh [--dry-run] reset
#   pad7-touch-ux.sh [--dry-run] install-override
#   pad7-touch-ux.sh [--dry-run] remove-override
set -eu

DIR=$(CDPATH= cd -- "$(dirname -- "$0")" && pwd)
SRC_OVERRIDE="$DIR/DisplayVendorID-55d8/DisplayProductID-1"
DST_DIR="/Library/Displays/Contents/Resources/Overrides/DisplayVendorID-55d8"
DST_OVERRIDE="$DST_DIR/DisplayProductID-1"
BAK_OVERRIDE="$DST_OVERRIDE.pre-pad7.bak"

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
    echo "pad7-touch-ux: root required for display override (use sudo or --dry-run)" >&2
    exit 1
  fi
}

# What apply may change, and what was there before it first did: "domain key type value", or "domain key absent". reset puts these back.
SAVED="$HOME/Library/Application Support/Pad7Control/touch-ux.before"
touched_keys() {
  cat <<'KEYS'
-g NSTableViewDefaultSizeMode
-g NSWindowResizeTime
com.apple.dock expose-animation-duration
com.apple.dock tilesize
com.apple.dock autohide
com.apple.dock autohide-delay
com.apple.dock autohide-time-modifier
com.apple.AppleMultitouchTrackpad Clicking
com.apple.driver.AppleBluetoothMultitouch.trackpad Clicking
com.apple.WindowManager GloballyEnabled
KEYS
}

save_before() {
  if [ "$DRY_RUN" = "1" ]; then printf '[dry-run] keep the present settings in %s\n' "$SAVED"; return 0; fi
  if [ -f "$SAVED" ]; then return 0; fi
  mkdir -p "$(dirname "$SAVED")"
  touched_keys | while read -r domain key; do
    if value=$(defaults read "$domain" "$key" 2>/dev/null); then
      printf '%s %s %s %s\n' "$domain" "$key" "$(defaults read-type "$domain" "$key" | sed 's/^Type is //')" "$value"
    else
      printf '%s %s absent\n' "$domain" "$key"
    fi
  done > "$SAVED.new"
  mv "$SAVED.new" "$SAVED"
}

restore_before() {
  while read -r domain key type value; do
    case "$type" in
      absent)  defaults delete "$domain" "$key" 2>/dev/null || true ;;
      boolean) defaults write "$domain" "$key" -bool "$([ "$value" = 0 ] && echo false || echo true)" ;;
      integer) defaults write "$domain" "$key" -int "$value" ;;
      float)   defaults write "$domain" "$key" -float "$value" ;;
      *)       defaults write "$domain" "$key" -string "$value" ;;
    esac
  done < "$SAVED"
  rm -f "$SAVED"
}

cmd_status() {
  if [ "$DRY_RUN" = "1" ]; then
    printf '[dry-run] status: checking Pad 7 11.2" Touch UX & HiDPI override\n'
    return 0
  fi
  echo "=== Xiaomi Pad 7 11.2\" Touch UX Status ==="
  printf 'HiDPI override:     %s\n' "$([ -f "$DST_OVERRIDE" ] && echo "installed ($DST_OVERRIDE)" || echo "not installed")"
  printf 'Sidebar size (1-3): %s\n' "$(defaults read -g NSTableViewDefaultSizeMode 2>/dev/null || echo default)"
  printf 'Dock tile size:     %s\n' "$(defaults read com.apple.dock tilesize 2>/dev/null || echo default)"
  printf 'Dock autohide:      %s\n' "$(defaults read com.apple.dock autohide 2>/dev/null || echo 0)"
  printf 'Stage Manager:      %s\n' "$(defaults read com.apple.WindowManager GloballyEnabled 2>/dev/null || echo 0)"
  printf 'Resize time (s):    %s\n' "$(defaults read -g NSWindowResizeTime 2>/dev/null || echo default)"
}

cmd_apply() {
  dock_size=52
  stage_mgr=0
  dock_hide=0
  while [ $# -gt 0 ]; do
    case "$1" in
      --stage-manager) stage_mgr=1; shift ;;
      --dock-autohide) dock_hide=1; shift ;;
      --dock-size)
        [ $# -ge 2 ] || { echo "--dock-size requires an integer" >&2; exit 2; }
        dock_size="$2"; shift 2 ;;
      *) echo "Unknown option: $1" >&2; exit 2 ;;
    esac
  done
  case "$dock_size" in ''|*[!0-9]*) echo "Invalid dock size: $dock_size" >&2; exit 2 ;; esac
  save_before

  # Touch-friendly Finder/Settings sidebar (3 = Large)
  run defaults write -g NSTableViewDefaultSizeMode -int 3
  # Crisp 120/144 Hz UI responsiveness: shorter window resize & Mission Control transitions
  run defaults write -g NSWindowResizeTime -float 0.05
  run defaults write com.apple.dock expose-animation-duration -float 0.12
  run defaults write com.apple.dock tilesize -int "$dock_size"
  if [ "$dock_hide" = "1" ]; then
    run defaults write com.apple.dock autohide -bool true
    run defaults write com.apple.dock autohide-delay -float 0.0
    run defaults write com.apple.dock autohide-time-modifier -float 0.25
  fi
  # Tap-to-click alignment for Virtual Trackpad & touch gestures
  run defaults write com.apple.AppleMultitouchTrackpad Clicking -bool true
  run defaults write com.apple.driver.AppleBluetoothMultitouch.trackpad Clicking -bool true
  if [ "$stage_mgr" = "1" ]; then
    run defaults write com.apple.WindowManager GloballyEnabled -bool true
  fi
  run killall Dock || true
}

cmd_reset() {
  if [ "$DRY_RUN" = "0" ] && [ -f "$SAVED" ]; then
    restore_before
    killall Dock || true
    return 0
  fi
  run defaults delete -g NSTableViewDefaultSizeMode || true
  run defaults delete -g NSWindowResizeTime || true
  run defaults delete com.apple.dock expose-animation-duration || true
  run defaults delete com.apple.dock tilesize || true
  run defaults delete com.apple.dock autohide || true
  run defaults delete com.apple.dock autohide-delay || true
  run defaults delete com.apple.dock autohide-time-modifier || true
  run defaults write com.apple.WindowManager GloballyEnabled -bool false || true
  run killall Dock || true
}

cmd_install_override() {
  require_root
  [ -f "$SRC_OVERRIDE" ] || { echo "Missing $SRC_OVERRIDE (run gen_pad7_display_override.py first)" >&2; exit 1; }
  run mkdir -p "$DST_DIR"
  if [ "$DRY_RUN" = "0" ] && [ -f "$DST_OVERRIDE" ] && [ ! -f "$BAK_OVERRIDE" ]; then
    cp "$DST_OVERRIDE" "$BAK_OVERRIDE"
  fi
  run cp "$SRC_OVERRIDE" "$DST_OVERRIDE"
  run chown root:wheel "$DST_OVERRIDE"
  run chmod 644 "$DST_OVERRIDE"
  echo "Installed Pad 7 1600x1068@2x HiDPI override at $DST_OVERRIDE (re-login or reboot to apply)."
}

cmd_remove_override() {
  require_root
  if [ "$DRY_RUN" = "0" ] && [ -f "$BAK_OVERRIDE" ]; then
    mv "$BAK_OVERRIDE" "$DST_OVERRIDE"
  else
    run rm -f "$DST_OVERRIDE"
  fi
  echo "Removed Pad 7 HiDPI override (re-login or reboot to restore default)."
}

cmd="${1:-status}"
if [ $# -gt 0 ]; then shift; fi
case "$cmd" in
  status)           cmd_status "$@" ;;
  apply)            cmd_apply "$@" ;;
  reset)            cmd_reset "$@" ;;
  install-override) cmd_install_override "$@" ;;
  remove-override)  cmd_remove_override "$@" ;;
  -h|--help|help)   sed -n '3,12p' "$0" ;;
  *) echo "Unknown command: $cmd" >&2; exit 2 ;;
esac
