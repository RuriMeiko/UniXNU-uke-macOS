#!/bin/bash
# daily15 = daily14 with a newer GPU driver and the password-sheet service: swaps the GPU bundle in the runtime package, packs, checks. Flashing is a separate step.
set -euo pipefail; cd /work/uke-macos; N=daily15; O=out/uke/macos-27.3-uke/uke-macos; RT=$O/runtime; I=/work/uke-macos/images
W=/home/rurimeiko/projects/unixnu-uke-allinone/worktrees/macos-orig; GPU=runtime-old/addon-gpu15.bin; TRUST=runtime-old/owner-trust-gpu15.bundle
grep -q unixnu_panel_hz <(strings -a $O/kernel/kernel.macho)
[ -e runtime-old/addon-daily14.final.bin ] || cp $RT/template-addon.bin runtime-old/addon-daily14.final.bin
[ -e runtime-old/owner-trust-daily14.bundle ] || cp $RT/owner-trust.bundle runtime-old/owner-trust-daily14.bundle
t=$(mktemp -d); python3 - $GPU $t <<'P'
import sys, pathlib
a=sys.argv; src=open('core/scripts/addon-add-dir.py').read(); i=src.index('def pad('); j=src.index('return files',i)+len('return files')
g={}; exec('import struct, zlib\nfrom pathlib import Path\n'+src[i:j]+'\n',g)
p='GPUBundles/NativeAdrenoMetalV2.bundle/'
for n,m,b in g['read'](a[1]):
    if n.startswith(p):
        f=pathlib.Path(a[2])/n[len(p):]; f.parent.mkdir(parents=True,exist_ok=True); f.write_bytes(b); f.chmod(m&0o777)
P
python3 core/scripts/addon-add-dir.py runtime-old/addon-daily14.final.bin $RT/template-addon.bin GPUBundles/NativeAdrenoMetalV2.bundle $t etc/ssh-debug debug-ssh/ssh Library/LaunchDaemons debug-ssh/daemons; rm -rf $t
python3 core/scripts/trust-append-module.py $TRUST $RT/owner-trust.bundle 8a9e39ecbb9cf9d72d2157a880b76b1bd3b2f993 44d6e9396d4268736eb7f607cc6d10b9bb0fdf45
bash pack.sh $N awdl=0 > pack-$N.log 2>&1 || { tail -5 pack-$N.log; exit 1; }
umask 077; cp $O/payload/payload.img $I/payload-$N.img
( cd core; UNIXNU_OUT=/work/uke-macos/out PATH=/usr/lib/llvm-21/bin:$PATH ./unixnu vendor_boot -D $W --stock ~/uke-backup/stock-20261228-uke/vendor_boot_b.img --ramdisk $I/payload-$N.img --verify-against -o $I/vendor_boot-macos-$N.img 2>&1 | tail -2 )
d=$(mktemp -d); mcopy -n -o -s -i $I/payload-$N.img ::/EFI/UniXNU $d/; T=$d/UniXNU/unixnu.toml
! grep -q data-reset $T; grep -q 'vsync=144' $T; grep -q uketextconsole $T; grep -q 'acm=3 sep=3' $T; n=$(sed -n 's/^args = "\(.*\)"$/\1/p' $T | tr -d '\n' | wc -c); echo "boot args $n"; [ $n -gt 900 ] && [ $n -lt 1000 ]; rm -rf $d
[ $(stat -c %s $I/vendor_boot-macos-$N.img) = 100663296 ]; H=$(sha256sum < $I/vendor_boot-macos-$N.img | cut -c1-64); echo $H > $I/$N.sha; echo "image $H; checks passed $(date +%T)"
