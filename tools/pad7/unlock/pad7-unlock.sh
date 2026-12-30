#!/bin/sh
# SPDX-License-Identifier: BSD-2-Clause-Patent
# pad7-unlock.sh: Safe Xiaomi Pad 7 installer, SSH-guarded enabler, and 1-command rollback
# for the OPPO Pad Mini Liquid Glass PIN/Pattern lock screen (OPDUnlock).
#
# Pad 7 differences handled automatically:
#   - Disables OPDIdleDisplayMonitor (kern.opd2515.idle_display_*) so uke-screend stays the sole display owner.
#   - Refuses to touch AuthorizationDB unless sshd is running (USB SSH emergency lifeline) and a backup exists.
#   - Uses built binaries from /work/uke-macos/apps/OPDUnlock/ (copied to the tablet before running).
#
# Usage:
#   pad7-unlock.sh [--dry-run] status
#   pad7-unlock.sh [--dry-run] install <opd-unlock-dir>
#   pad7-unlock.sh [--dry-run] enable [--allow-no-ssh]
#   pad7-unlock.sh [--dry-run] rollback
set -eu

SUPPORT_DIR="/Library/Application Support/org.unixnu.OPDUnlock"
BACKUP_DIR="$SUPPORT_DIR/backup"
PLUGIN_DIR="/Library/Security/SecurityAgentPlugins"
DAEMON_LABEL="org.unixnu.opd-unlockd"
DAEMON_PLIST="/Library/LaunchDaemons/$DAEMON_LABEL.plist"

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
    echo "pad7-unlock: must run as root (or pass --dry-run)" >&2
    exit 1
  fi
}

cmd_status() {
  if [ "$DRY_RUN" = "1" ]; then
    printf '[dry-run] status: check OPDUnlock daemon, plugin, authdb backup, and sshd lifeline\n'
    return 0
  fi
  echo "=== Pad 7 OPDUnlock (PIN / Pattern Lock Screen) Status ==="
  printf 'Daemon binary:  %s\n' "$([ -x "$SUPPORT_DIR/opd-unlockd" ] && echo installed || echo missing)"
  printf 'Auth plugin:    %s\n' "$([ -d "$PLUGIN_DIR/OPDUnlockPlugin.bundle" ] && echo installed || echo missing)"
  printf 'AuthDB backup:  %s\n' "$([ -f "$BACKUP_DIR/system.login.console.plist" ] && echo present || echo none)"
  printf 'Idle monitor:   %s\n' "$(cat "$SUPPORT_DIR/idle_display.json" 2>/dev/null || echo default)"
  if [ -x "$SUPPORT_DIR/opd-unlock-ctl" ]; then
    "$SUPPORT_DIR/opd-unlock-ctl" status || true
  fi
}

cmd_install() {
  src="${1:-}"
  [ -n "$src" ] && [ -d "$src" ] || { echo "Usage: pad7-unlock.sh install <opd-unlock-dir>" >&2; exit 2; }
  require_root
  for req in opd-unlockd opd-unlock-ctl org.unixnu.opd-unlockd.plist restore_authdb.sh; do
    [ -f "$src/$req" ] || { echo "Missing $src/$req" >&2; exit 1; }
  done
  [ -d "$src/OPDUnlockPlugin.bundle" ] || { echo "Missing $src/OPDUnlockPlugin.bundle" >&2; exit 1; }

  run launchctl bootout "system/$DAEMON_LABEL" || true
  run mkdir -p "$SUPPORT_DIR" "$BACKUP_DIR" "$PLUGIN_DIR"
  run chmod 755 "$SUPPORT_DIR"
  run chmod 700 "$BACKUP_DIR"
  run cp "$src/opd-unlockd" "$src/opd-unlock-ctl" "$src/restore_authdb.sh" "$SUPPORT_DIR/"
  run chmod 755 "$SUPPORT_DIR/opd-unlockd" "$SUPPORT_DIR/opd-unlock-ctl" "$SUPPORT_DIR/restore_authdb.sh"
  run chown root:wheel "$SUPPORT_DIR/opd-unlockd" "$SUPPORT_DIR/opd-unlock-ctl" "$SUPPORT_DIR/restore_authdb.sh"

  run rm -rf "$PLUGIN_DIR/OPDUnlockPlugin.bundle"
  run cp -R "$src/OPDUnlockPlugin.bundle" "$PLUGIN_DIR/"
  run chown -R root:wheel "$PLUGIN_DIR/OPDUnlockPlugin.bundle"

  # Keep OPPO's idle-display monitor disabled on Pad 7: uke-screend owns display sleep.
  if [ "$DRY_RUN" = "1" ]; then
    printf '[dry-run] write %s/idle_display.json = {"mode":0}\n' "$SUPPORT_DIR"
  else
    printf '{"mode":0}\n' > "$SUPPORT_DIR/idle_display.json"
    chown root:wheel "$SUPPORT_DIR/idle_display.json"
    chmod 644 "$SUPPORT_DIR/idle_display.json"
  fi

  run cp "$src/org.unixnu.opd-unlockd.plist" "$DAEMON_PLIST"
  run chown root:wheel "$DAEMON_PLIST"
  run chmod 644 "$DAEMON_PLIST"
  run launchctl bootstrap system "$DAEMON_PLIST"
  echo "Installed OPDUnlock daemon & plugin (AuthDB NOT modified yet)."
  echo "Next: configure a PIN or 9-dot pattern in OPDTouchControl, then run: sudo pad7-unlock.sh enable"
}

cmd_enable() {
  allow_no_ssh=0
  if [ "${1:-}" = "--allow-no-ssh" ]; then allow_no_ssh=1; fi
  require_root

  if [ "$allow_no_ssh" = "0" ] && [ "$DRY_RUN" = "0" ]; then
    # launchd listens on port 22 itself and starts sshd for each connection: "state = running" is never seen between them.
    if ! launchctl print system/com.openssh.sshd >/dev/null 2>&1 || ! netstat -anp tcp 2>/dev/null | grep -q '[.]22 .*LISTEN'; then
      echo "REFUSED: remote login is off. Keep USB SSH available as a recovery lifeline before editing AuthDB (or pass --allow-no-ssh)." >&2
      exit 1
    fi
  elif [ "$DRY_RUN" = "1" ] && [ "$allow_no_ssh" = "0" ]; then
    printf '[dry-run] verify that remote login (port 22) is on\n'
  fi

  run mkdir -p "$BACKUP_DIR"
  if [ "$DRY_RUN" = "1" ]; then
    printf '[dry-run] backup system.login.console and system.login.screensaver to %s\n' "$BACKUP_DIR"
  else
    [ -f "$BACKUP_DIR/system.login.console.plist" ] || security authorizationdb read system.login.console > "$BACKUP_DIR/system.login.console.plist"
    [ -f "$BACKUP_DIR/system.login.screensaver.plist" ] || security authorizationdb read system.login.screensaver > "$BACKUP_DIR/system.login.screensaver.plist"
    chmod 600 "$BACKUP_DIR"/*.plist
  fi

  run "$SUPPORT_DIR/opd-unlock-ctl" enable-authdb
  echo "OPDUnlock enabled. Emergency rollback over SSH: sudo pad7-unlock.sh rollback"
}

cmd_rollback() {
  require_root
  if [ "$DRY_RUN" = "0" ] && [ -x "$SUPPORT_DIR/restore_authdb.sh" ]; then
    bash "$SUPPORT_DIR/restore_authdb.sh"
    return 0
  fi
  run bash "$SUPPORT_DIR/restore_authdb.sh"
}

cmd="${1:-status}"
if [ $# -gt 0 ]; then shift; fi
case "$cmd" in
  status)   cmd_status "$@" ;;
  install)  cmd_install "$@" ;;
  enable)   cmd_enable "$@" ;;
  rollback) cmd_rollback "$@" ;;
  -h|--help|help) sed -n '11,16p' "$0" ;;
  *) echo "Unknown command: $cmd" >&2; exit 2 ;;
esac
