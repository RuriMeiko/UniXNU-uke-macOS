#!/bin/sh
# Install Pad7Control.app + pad7-tune.sh + pad7-perfd + Tianma 0a ICC profile on Pad 7 (runs as root on macOS).
set -eu
DIR=$(CDPATH= cd -- "$(dirname -- "$0")" && pwd)
PAD7=$(CDPATH= cd -- "$DIR/.." && pwd)
BUILD="${1:-$DIR/build}"

U=$(stat -f %Su /dev/console); I=$(id -u "$U")
[ "$I" -ge 500 ] || { echo "No GUI user logged in on /dev/console" >&2; exit 1; }

# 1. Install pad7-tune.sh & pad7-touch-ux.sh + least-privilege sudoers for 1-tap Pad7Control actions
mkdir -p /usr/local/bin /var/db/pad7-tune /etc/sudoers.d
cp "$PAD7/tune/pad7-tune.sh" /usr/local/bin/pad7-tune.sh
chown root:wheel /usr/local/bin/pad7-tune.sh; chmod 755 /usr/local/bin/pad7-tune.sh
if [ -f "$PAD7/ux/pad7-touch-ux.sh" ]; then
  cp "$PAD7/ux/pad7-touch-ux.sh" /usr/local/bin/pad7-touch-ux.sh
  chown root:wheel /usr/local/bin/pad7-touch-ux.sh; chmod 755 /usr/local/bin/pad7-touch-ux.sh
  sh "$PAD7/ux/pad7-touch-ux.sh" install-override || true
fi
SUDO_TMP=$(mktemp /tmp/pad7-sudoers.XXXXXX)
cat > "$SUDO_TMP" <<'SUD'
# Least-privilege 1-tap control for Pad7Control.app (only root-owned pad7-tune.sh)
%admin ALL=(root) NOPASSWD: /usr/local/bin/pad7-tune.sh mode *, /usr/local/bin/pad7-tune.sh cct *, /usr/local/bin/pad7-tune.sh lean-8gb *, /usr/local/bin/pad7-tune.sh fastboot --reboot
SUD
if visudo -cf "$SUDO_TMP" >/dev/null 2>&1; then
  cp "$SUDO_TMP" /etc/sudoers.d/pad7-control
  chown root:wheel /etc/sudoers.d/pad7-control
  chmod 440 /etc/sudoers.d/pad7-control
fi
rm -f "$SUDO_TMP"

# 2. Install ICC helper + Tianma 0a profile
if [ -x "$BUILD/bin/pad7-set-icc" ]; then
  cp "$BUILD/bin/pad7-set-icc" "$PAD7/color/pad7-set-icc"
  sh "$PAD7/color/install-color.sh" 0a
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
