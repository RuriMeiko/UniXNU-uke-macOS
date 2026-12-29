#!/bin/bash
# flash-wait.sh IMAGE SHA256: waits up to 55 min for the Pad in fastboot, writes vendor_boot_b only, restarts, then waits for SSH.
F=~/.local/share/uke-platform-tools/fastboot; I=$1; H=$2; end=$((SECONDS+3300)); q(){ timeout 6 $F -s 6e87bb98 getvar product 2>&1 | grep -q "product: uke"; }
until lsusb -d 18d1:d00d >/dev/null; do [ $SECONDS -lt $end ] || { echo "het gio"; exit 1; }; sleep 3; done; sleep 4
q || for n in 1 2 3; do timeout 35 python3 /work/uke-macos/fb-unstick.py; sleep 1; q && break; done
q || { echo "fastboot khong tra loi"; exit 1; }; [ "$(sha256sum < $I | cut -c1-64)" = "$H" ] || { echo "sai ma anh"; exit 1; }
timeout 100 $F -s 6e87bb98 flash vendor_boot_b $I 2>&1 && timeout 10 $F -s 6e87bb98 set_active b 2>&1 && timeout 10 $F -s 6e87bb98 reboot 2>&1 || { echo "nap loi"; exit 1; }
echo "da nap $(date +%T)"; sleep 30; for i in $(seq 1 150); do nc -z -w2 10.77.0.214 22 2>/dev/null && { echo "SSH mo $(date +%T)"; exit 0; }; sleep 3; done; echo "chua thay SSH"
