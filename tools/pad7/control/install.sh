#!/bin/sh
# Install Pad7Control.app + pad7-tune.sh + pad7-perfd + the color profiles on Pad 7 (runs as root on macOS).
#   install.sh [BUILD]        PAD7_PROFILE=0a|0b|p3 chooses the display profile; without it the one in use stays.
set -eu
DIR=$(CDPATH= cd -- "$(dirname -- "$0")" && pwd)
PAD7=$(CDPATH= cd -- "$DIR/.." && pwd)
BUILD="${1:-$DIR/build}"

U=$(stat -f %Su /dev/console); I=$(id -u "$U")
[ "$I" -ge 500 ] || { echo "No GUI user logged in on /dev/console" >&2; exit 1; }

# 1. Install pad7-tune.sh
mkdir -p /usr/local/bin /var/db/pad7-tune
cp "$PAD7/tune/pad7-tune.sh" /usr/local/bin/pad7-tune.sh
chown root:wheel /usr/local/bin/pad7-tune.sh; chmod 755 /usr/local/bin/pad7-tune.sh
for t in pad7-wallpaper pad7-sound; do
  [ -x "$BUILD/bin/$t" ] || continue
  cp "$BUILD/bin/$t" /usr/local/bin/$t; chown root:wheel /usr/local/bin/$t; chmod 755 /usr/local/bin/$t
done
if [ -f "$PAD7/ux/pad7-touch-ux.sh" ]; then
  # Its display override is not installed: the tablet starts at 1600x1068@2x = 3200x2136 by itself.
  cp "$PAD7/ux/pad7-touch-ux.sh" /usr/local/bin/pad7-touch-ux.sh
  chown root:wheel /usr/local/bin/pad7-touch-ux.sh; chmod 755 /usr/local/bin/pad7-touch-ux.sh
fi
# One tap for what needs root: exactly these commands of the root-owned tool, which sets its own PATH.
mkdir -p /etc/sudoers.d
SUDO_TMP=$(mktemp /tmp/pad7-sudoers.XXXXXX)
cat > "$SUDO_TMP" <<'SUD'
# Pad7Control.app: memory saver and restart into fastboot without a password
%admin ALL=(root) NOPASSWD: /usr/local/bin/pad7-tune.sh lean-8gb apply, /usr/local/bin/pad7-tune.sh lean-8gb apply --deep, /usr/local/bin/pad7-tune.sh lean-8gb revert, /usr/local/bin/pad7-tune.sh fastboot --reboot
SUD
if visudo -cf "$SUDO_TMP" >/dev/null 2>&1; then
  cp "$SUDO_TMP" /etc/sudoers.d/pad7-control
  chown root:wheel /etc/sudoers.d/pad7-control
  chmod 440 /etc/sudoers.d/pad7-control
fi
rm -f "$SUDO_TMP"
# The two choices the menu bar app writes belong to the user at the screen; pad7-perfd checks what it reads from them.
[ -f /var/db/pad7-tune/perf-mode ] || printf 'auto\n' > /var/db/pad7-tune/perf-mode
[ -f /var/db/pad7-tune/cct ] || printf '0\n' > /var/db/pad7-tune/cct
chown "$U" /var/db/pad7-tune/perf-mode /var/db/pad7-tune/cct; chmod 644 /var/db/pad7-tune/perf-mode /var/db/pad7-tune/cct

# 2. Install the ICC helper and the profiles of both panels. Which panel a tablet has is not known here, so no choice is made for it.
if [ -x "$BUILD/bin/pad7-set-icc" ]; then
  cp "$BUILD/bin/pad7-set-icc" "$PAD7/color/pad7-set-icc"
  sh "$PAD7/color/install-color.sh" files
  if [ -n "${PAD7_PROFILE:-}" ]; then launchctl asuser "$I" sudo -u "$U" sh "$PAD7/color/install-color.sh" use "$PAD7_PROFILE"; fi
fi

# 3. Install pad7-perfd LaunchDaemon
if [ -x "$BUILD/bin/pad7-perfd" ]; then
  cp "$BUILD/bin/pad7-perfd" "$PAD7/perf/pad7-perfd"
  sh "$PAD7/perf/install.sh"
fi

# 4. Install Pad7Control.app LaunchAgent
if [ -d "$BUILD/Pad7Control.app" ]; then
  L=org.unixnu.pad7-control
  P=/Library/LaunchAgents/$L.plist
  launchctl bootout "gui/$I/$L" 2>/dev/null || true
  rm -rf /Applications/Pad7Control.app
  cp -R "$BUILD/Pad7Control.app" /Applications/Pad7Control.app
  chown -R root:wheel /Applications/Pad7Control.app
  cat > "$P" <<EOF
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0"><dict>
  <key>Label</key><string>$L</string>
  <key>ProgramArguments</key><array><string>/Applications/Pad7Control.app/Contents/MacOS/Pad7Control</string></array>
  <key>RunAtLoad</key><true/>
  <key>KeepAlive</key><dict><key>SuccessfulExit</key><false/></dict>
  <key>LimitLoadToSessionType</key><string>Aqua</string>
</dict></plist>
EOF
  chown root:wheel "$P"; chmod 644 "$P"
  launchctl bootstrap "gui/$I" "$P"
fi
echo "Installed Pad 7 optimization suite cleanly."
