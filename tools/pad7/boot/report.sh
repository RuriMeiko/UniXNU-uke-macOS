#!/bin/sh
# Owner's boot report: gathers this boot's health and shows it on the screen, so a photo is enough. Reads only, except one
# Wi-Fi service restart when no network was heard. usage: report.sh SECONDS_AFTER_START
L=/var/log/unixnu-debug; R=/Users/Shared/uke-bao-cao.txt; T=$L/report.tmp
sleep "${1:-90}"
wifi() { dmesg | grep -E 'UKE WIFI (STATS|TEXT|WHERE)' | tail -3 | cut -c1-150; }
{
  echo "BAO CAO PAD 7  $(date '+%d/%m %H:%M:%S')  $(uptime | sed 's/.*up/up/')"
  echo "-- kernel"; uname -v | cut -c1-140; sysctl -n hw.pagesize hw.memsize | tr '\n' ' '; echo
  echo "-- CPU"
  top -l 2 -s 3 -n 12 -o cpu -stats pid,command,cpu,mem,time | awk '/^Processes/{n++} n==2' | grep -vE '^(Shared|MemReg|VM:|Networks|Disks|$)' | cut -c1-120
  echo "-- swap / nhiet"; sysctl -n vm.swapusage; pmset -g therm 2>/dev/null | grep -v '^Note' | head -3
  echo "-- GPU / man hinh"
  ioreg -l -w0 | grep -oE '"(MetalPluginName|MetalPluginClassName|IOGLBundleName)" = "[^"]*"' | sort | uniq -c
  ls /Library/GPUBundles | tr '\n' ' '; echo
  for k in kern.unixnu_gpu_dcvs kern.unixnu_disp_rej hw.unixnu_dpu_ubwc_scanout kern.unixnu_cpu_sched; do sysctl $k 2>&1 | cut -c1-190; done
  echo "-- sap ung dung (so lan, ten)"
  find /Library/Logs/DiagnosticReports /Users/${PAD_USER:-pad}/Library/Logs/DiagnosticReports -name '*.ips' 2>/dev/null | sed -E 's|.*/||; s/-[0-9]{4}-.*//' | sort | uniq -c | sort -rn | head -8
  echo "-- Wi-Fi"; pgrep -l wpa_supplicant; wifi
  tail -2 /var/log/unixnu-wifi.log | cut -c1-150
  ifconfig en0 | grep -E 'inet |status'
  echo "-- Safari"; dmesg | grep -iE 'App cryptex' | tail -2 | cut -c1-150
  echo "-- ngu/thuc"; pmset -g log 2>/dev/null | grep -E ' (Sleep|Wake|DarkWake) ' | tail -3 | cut -c1-130
} > $T 2>&1
if ! dmesg | grep 'UKE WIFI STATS' | tail -1 | grep -qE 'bss=[1-9]'; then
  launchctl kickstart -k system/org.unixnu.wifi.supplicant; sleep 45
  { echo "-- Wi-Fi sau khi khoi dong lai dich vu"; wifi; ifconfig en0 | grep -E 'inet |status'; } >> $T 2>&1
fi
cp $T $R; chmod 644 $R; cp $T "$L/report-$(date +%H%M%S).txt"
dmesg > $L/dmesg-report.txt
U=$(stat -f %u /dev/console)
[ "$U" -ge 500 ] && launchctl asuser "$U" sudo -u "#$U" open -a TextEdit $R
exit 0
