#!/bin/sh
# Saves the owner's network, joins it, asks DHCP for an address, and joins again whenever en0 has had no address for a while.
# Steps aside while any network gives en0 an address, so another network chosen by hand is left alone. Never logs the key.
F=/private/var/ngpu/etc/ssh-debug/wifi-net.txt; chown root:wheel $F; chmod 600 $F
SSID=$(sed -n 1p $F); KEY=$(sed -n 2p $F); [ -n "$SSID" ] || exit 0
say() { echo "$(date '+%H:%M:%S') $*"; }
clean() { sed "s/$KEY/***/g" | cut -c1-200; }
up() { ifconfig en0 2>/dev/null | grep 'inet ' | grep -qv 'inet 169\.254\.'; }
# A command that never returns must not stop the loop.
lim() { t=$1; shift; "$@" & p=$!; ( sleep $t; kill $p ) >/dev/null 2>&1 & w=$!; wait $p; r=$?; kill $w 2>/dev/null; return $r; }
i=0; until networksetup -getairportpower en0 2>&1 | grep -q ': O'; do i=$((i+1)); [ $i -ge 60 ] && break; sleep 2; done
say "wifi service ready after $i tries: $(networksetup -getairportpower en0 2>&1)"
SVC=$(networksetup -listnetworkserviceorder | grep -B1 'Device: en0)' | head -1 | sed 's/^([0-9*]*) //')
networksetup -addpreferredwirelessnetworkatindex en0 "$SSID" 0 WPA2 "$KEY" 2>&1 | clean
[ -n "$SVC" ] && networksetup -setdhcp "$SVC" 2>&1 | clean
say "saved; service '$SVC'"
down=2; try=0; was=
while :; do
  if up; then
    down=0; try=0; a=$(ipconfig getifaddr en0); [ "$a" = "$was" ] || say "address $a"; was=$a
  else
    [ -n "$was" ] && say "address lost"; was=; down=$((down+1))
    if [ $down -ge 3 ]; then
      try=$((try+1)); down=0
      if [ $((try % 6)) = 0 ]; then say "restart the wifi helper"; lim 15 launchctl kickstart -k system/org.unixnu.wifi.supplicant 2>&1 | clean; sleep 5
      elif [ $((try % 3)) = 0 ]; then say "radio off and on"; networksetup -setairportpower en0 off; sleep 3; networksetup -setairportpower en0 on; sleep 6; fi
      say "join try $try"; lim 45 networksetup -setairportnetwork en0 "$SSID" "$KEY" 2>&1 | clean
      say "status: $(ifconfig en0 | grep status:)"
      if ! up && ifconfig en0 | grep -q 'status: active'; then sleep 6; up || { say "ask DHCP again"; ipconfig set en0 DHCP; sleep 8; }; fi
    fi
  fi
  sleep 5
done
