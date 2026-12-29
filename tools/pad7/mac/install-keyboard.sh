#!/bin/sh
# Runs on the Pad as root, from the folder holding OPDTouchControl.app. Installs the on-screen keyboard for the logged-in user only.
set -e
U=$(stat -f %Su /dev/console); I=$(id -u "$U"); [ "$I" -ge 500 ] || { echo "no user is logged in"; exit 1; }
L=org.unixnu.opd-touch-ui; P=/Library/LaunchAgents/$L.plist
launchctl bootout gui/$I/$L 2>/dev/null || true
rm -rf /Applications/OPDTouchControl.app; cp -R OPDTouchControl.app /Applications/; chown -R root:wheel /Applications/OPDTouchControl.app
printf en > /Users/Shared/org.unixnu.opd2515.language; chown "$U" /Users/Shared/org.unixnu.opd2515.language
cat > $P <<X
<?xml version="1.0" encoding="UTF-8"?><!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0"><dict><key>Label</key><string>$L</string>
<key>ProgramArguments</key><array><string>/Applications/OPDTouchControl.app/Contents/MacOS/OPDTouchControl</string></array>
<key>EnvironmentVariables</key><dict><key>OPD_SKIP_ONBOARDING</key><string>1</string></dict>
<key>RunAtLoad</key><true/><key>KeepAlive</key><dict><key>SuccessfulExit</key><false/></dict><key>ThrottleInterval</key><integer>20</integer>
<key>LimitLoadToSessionType</key><string>Aqua</string></dict></plist>
X
chown root:wheel $P; chmod 644 $P
launchctl bootstrap gui/$I $P; sleep 4; launchctl print gui/$I/$L | grep -E "state|last exit|pid"
