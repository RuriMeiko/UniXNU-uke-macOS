#!/bin/sh
# Ensures the owner's fallback network is saved in macOS preferred networks (without overriding
# existing home/user networks or kicking wpa_supplicant / toggling Wi-Fi power). Never logs the key.
F=/private/var/ngpu/etc/ssh-debug/wifi-net.txt
[ -f "$F" ] || exit 0
chown root:wheel "$F"; chmod 600 "$F"
SSID=$(sed -n 1p "$F"); KEY=$(sed -n 2p "$F"); [ -n "$SSID" ] || exit 0
say() { echo "$(date '+%H:%M:%S') $*"; }
clean() { sed "s/$KEY/***/g" | cut -c1-200; }
i=0; until networksetup -getairportpower en0 2>&1 | grep -q ': O'; do i=$((i+1)); [ $i -ge 30 ] && break; sleep 2; done
say "wifi service ready after $i tries: $(networksetup -getairportpower en0 2>&1)"
SVC=$(networksetup -listnetworkserviceorder | grep -B1 'Device: en0)' | head -1 | sed 's/^([0-9*]*) //')
[ -n "$SVC" ] && networksetup -setdhcp "$SVC" 2>&1 | clean
if ! networksetup -listpreferredwirelessnetworks en0 2>/dev/null | grep -Fqx "	$SSID"; then
  networksetup -addpreferredwirelessnetworkatindex en0 "$SSID" 99 WPA2 "$KEY" 2>&1 | clean
  say "added fallback preferred network; service '$SVC'"
else
  say "fallback preferred network already present; letting macOS manage Wi-Fi"
fi
