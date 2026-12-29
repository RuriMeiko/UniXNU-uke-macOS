#!/bin/sh
# Collects the Wi-Fi driver's log lines while they are still in the kernel's buffer, and shows them on the screen once when the
# tablet still has no address some minutes after the desktop came up. Reads only.
L=/var/log/unixnu-debug; W=$L/wifi-all.txt; R=/Users/Shared/uke-wifi.txt; : > $W; n=0; shown=0
while :; do
  dmesg | tr '\r' '\n' | grep -oE '(UKE WIFI|wifi-net: |wifi-awdl: ).*' | grep -vE 'uke dp|rxdma|WIFI (WHERE|WPSS|DIAG|TEXT|STATS)|CTL: (send|receive|rcvd|HDR)|op 8 |scan result|type (1|9|11|15|19|21|207) get|link quality' | cut -c1-240 > $W.new
  cat $W $W.new | awk '!s[$0]++' | tail -4000 > $W.all && mv $W.all $W; rm -f $W.new
  if ifconfig en0 | grep -q 'inet '; then n=0; else n=$((n+1)); fi
  if [ $n -ge 24 ] && [ $shown = 0 ]; then
    shown=1; U=$(stat -f %u /dev/console)
    { echo "WI-FI CHUA VAO DUOC  $(date '+%H:%M:%S')  $(uptime)"; echo "-- driver"; grep -vE 'link quality|request [0-9]+: type' $W | tail -34 | cut -c1-170
      echo "-- tu noi"; tail -10 $L/wifi-join.log; echo "-- supplicant"; tail -14 /var/log/unixnu-wifi.log | cut -c1-170; ifconfig en0 | grep -E 'status|inet|ether'; } > $R 2>&1
    chmod 644 $R; [ "$U" -ge 500 ] && launchctl asuser "$U" sudo -u "#$U" open -a TextEdit $R
  fi
  sleep 10
done
