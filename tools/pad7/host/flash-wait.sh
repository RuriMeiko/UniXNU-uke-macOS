#!/bin/bash
# flash-wait.sh IMAGE SHA256: waits up to 55 min for the Pad in fastboot, writes vendor_boot_b only, restarts, then waits for SSH.
F=~/.local/share/uke-platform-tools/fastboot; I=$1; H=$2; end=$((SECONDS+3300)); q(){ timeout 6 $F -s ${PAD_SERIAL:?} getvar product 2>&1 | grep -q "product: uke"; }
until lsusb -d 18d1:d00d >/dev/null; do [ $SECONDS -lt $end ] || { echo "het gio"; exit 1; }; sleep 3; done; sleep 4
q || { python3 -c "
import os,fcntl,subprocess,re
o=subprocess.run(['lsusb','-d','18d1:d00d'],capture_output=True,text=True).stdout;m=re.match(r'Bus (\d+) Device (\d+)',o)
fd=os.open(f'/dev/bus/usb/{m[1]}/{m[2]}',os.O_WRONLY);fcntl.ioctl(fd,0x5514,0)"; sleep 3; }
q || { echo "fastboot khong tra loi"; exit 1; }; [ "$(sha256sum < $I | cut -c1-64)" = "$H" ] || { echo "sai ma anh"; exit 1; }
timeout 100 $F -s ${PAD_SERIAL:?} flash vendor_boot_b $I 2>&1 && timeout 10 $F -s ${PAD_SERIAL:?} set_active b 2>&1 && timeout 10 $F -s ${PAD_SERIAL:?} reboot 2>&1 || { echo "nap loi"; exit 1; }
echo "da nap $(date +%T)"; sleep 30; for i in $(seq 1 150); do nc -z -w2 ${PAD_WIFI:?} 22 2>/dev/null && { echo "SSH mo $(date +%T)"; exit 0; }; sleep 3; done; echo "chua thay SSH"
