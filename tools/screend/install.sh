#!/bin/sh
# install.sh install [uke-screend options] | remove | status      on the tablet as root, next to uke-screend and its plist
set -e; L=org.unixnu.uke-screend; P=/Library/LaunchDaemons/$L.plist; B=/usr/local/libexec/uke-screend; D=$(cd "$(dirname "$0")" && pwd)
stop() { launchctl bootout system/$L 2>/dev/null || true; for i in 1 2 3 4 5; do launchctl print system/$L >/dev/null 2>&1 || break; sleep 1; done; }
case "${1:-}" in
install) shift; sysctl -n kern.unixnu_screen_mode >/dev/null || { echo "this kernel has no screen mode"; exit 1; }
  stop; mkdir -p /usr/local/libexec; install -o root -g wheel -m 755 "$D/uke-screend" $B; install -o root -g wheel -m 644 "$D/$L.plist" $P
  for a in "$@"; do plutil -insert ProgramArguments -string "$a" -append $P; done
  launchctl enable system/$L; launchctl bootstrap system $P; sleep 1; launchctl print system/$L | grep -E "state =|pid =" | head -2;;
remove) stop; rm -f $P $B; sysctl kern.unixnu_screen_mode=0 kern.unixnu_screen_off=0; pmset -a disablesleep 1; echo removed;;
status) launchctl print system/$L | grep -E "state =|pid =" | head -2; sysctl kern.unixnu_screen_mode kern.unixnu_screen_off kern.unixnu_sleep_wake_after kern.unixnu_sleep_stats; tail -15 /var/log/uke-screend.log;;
*) sed -n 2p "$0"; exit 2;;
esac
