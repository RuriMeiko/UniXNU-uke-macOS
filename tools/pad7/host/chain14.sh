#!/bin/bash
# Waits for the Mac's kernel, checks it, packs daily11 and hands it to flash-wait.sh. Stops at the first check that fails.
set -euo pipefail; cd /work/uke-macos; N=daily14; O=out/uke/macos-27.3-uke/uke-macos; RT=$O/runtime; I=/work/uke-macos/images
R='~/uke-macos-build/UniXNU/out/uke/macos-27.3-uke/uke-macos'; W=/home/rurimeiko/projects/unixnu-uke-allinone/worktrees/macos-orig
until ssh -o BatchMode=yes mydnc-mac '! pgrep -f mac-build-kernel.sh >/dev/null'; do sleep 5; done
ssh -o BatchMode=yes mydnc-mac 'grep -q "STEP done" ~/uke-macos-build/build-prime.log' || { echo "BUILD FAILED"; ssh mydnc-mac 'tail -15 ~/uke-macos-build/build-prime.log' | cut -c1-300; exit 1; }
[ -d kernel-daily12 ] || cp -a $O/kernel kernel-daily12
rsync -a mydnc-mac:"$R/kernel/" $O/kernel/
h=$(ssh mydnc-mac "shasum -a 256 $R/kernel/kernel.macho" | cut -c1-64); [ "$h" = "$(sha256sum < $O/kernel/kernel.macho | cut -c1-64)" ]; echo "kernel $h"
s=$(mktemp); strings -a $O/kernel/kernel.macho > $s
for w in unixnu_sched_place unixnu_next_boot unixnu_panel_hz unixnu_sched_prime 'no unixnu partition'; do grep -q "$w" $s || { echo "THIEU: $w"; exit 1; }; done
! grep -q 'no userdata partition' $s || { echo "SAI: kernel tim userdata"; exit 1; }; rm $s
cp $RT/template-addon.bin runtime-old/addon-$N.bin; python3 core/scripts/addon-add-dir.py runtime-old/addon-$N.bin $RT/template-addon.bin etc/ssh-debug debug-ssh/ssh
bash pack.sh $N awdl=0 > pack-$N.log 2>&1 || { tail -5 pack-$N.log; exit 1; }
umask 077; cp $O/payload/payload.img $I/payload-$N.img
( cd core; UNIXNU_OUT=/work/uke-macos/out PATH=/usr/lib/llvm-21/bin:$PATH ./unixnu vendor_boot -D $W --stock ~/uke-backup/stock-20261228-uke/vendor_boot_b.img --ramdisk $I/payload-$N.img --verify-against -o $I/vendor_boot-macos-$N.img 2>&1 | tail -2 )
python3 - $O/kernel/kernel.macho <<'P'
import struct,sys
d=open(sys.argv[1],'rb').read(); n,=struct.unpack_from('<I',d,16); o=32; r=[]
for _ in range(n):
    c,z=struct.unpack_from('<II',d,o)
    if c==0x80000035: r.append(d[o+struct.unpack_from('<I',d,o+24)[0]:o+z].split(b'\0')[0].decode())
    o+=z
print(len(r),'drivers in the kernel'); assert 'com.apple.driver.AppleUSBDeviceNCM' in r and 'com.apple.driver.AppleUSBDeviceMux' in r
P
d=$(mktemp -d); mcopy -n -o -s -i $I/payload-$N.img ::/EFI/UniXNU $d/
grep -aq 6fcd28c $d/UniXNU/Payloads/kernel.macho.adt; ! grep -q data-reset $d/UniXNU/unixnu.toml; grep -q 'vsync=144' $d/UniXNU/unixnu.toml; grep -q 'edge-prime-cpu=7' $d/UniXNU/unixnu.toml
xz -dc --format=lzma $d/UniXNU/Payloads/kernel.macho.lzma | strings -a | grep -c unixnu_sched_place; rm -rf $d
[ $(stat -c %s $I/vendor_boot-macos-$N.img) = 100663296 ]; H=$(sha256sum < $I/vendor_boot-macos-$N.img | cut -c1-64); echo $H > $I/$N.sha; echo "image $H; checks passed $(date +%T)"
# The tablet goes to fastboot by itself when it is online; otherwise flash-wait.sh waits for the owner to do it.
r=$(timeout 25 ~/.config/uke-pad7/pad -r 'sysctl kern.unixnu_next_boot=1; sysctl -n kern.unixnu_next_boot; (sleep 2; shutdown -r now) > /dev/null 2>&1 &' 2>&1) && echo "restart to fastboot asked: $r" || echo "tablet offline, needs a hand: $r"
exec ./flash-wait.sh $I/vendor_boot-macos-$N.img $H
