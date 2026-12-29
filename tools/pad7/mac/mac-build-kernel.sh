#!/bin/bash
# Original project's CI recipe (build-kernel-min.yml, uke-macos_defconfig) on macOS. Never touches a tablet.
set -euo pipefail
R=~/uke-macos-build; C=$R/UniXNU; D=$R/UniXNU-uke; cd $R
B=/opt/homebrew; export HOMEBREW_NO_AUTO_UPDATE=1 HOMEBREW_NO_INSTALL_UPGRADE=1 HOMEBREW_NO_INSTALL_CLEANUP=1 HOMEBREW_NO_INSTALLED_DEPENDENTS_CHECK=1 HOMEBREW_NO_ENV_HINTS=1
test -x bin/python3
step(){ echo "== $(date +%T) STEP $*"; }
step tools; for f in cmake ninja mtools dtc lzfse llvm; do $B/bin/brew list --versions $f >/dev/null || $B/bin/brew install $f; done
export PATH=$R/bin:$B/bin:$PATH:$B/opt/llvm/bin
for t in git make clang cmake ninja unifdef mtools dtc xcodebuild llvm-nm llvm-objcopy; do command -v $t; done; python3 -c 'import tomllib,sys; print(sys.version)'; df -g /System/Volumes/Data | tail -1
st(){ (cd $C; ./unixnu status --json -D $D 2>/dev/null | python3 -c 'import json,sys;print(json.load(sys.stdin)["output"])'); }
cd $C
step contract; (cd $D; python3 scripts/check-core-contract.py --core $C; python3 scripts/check-patch-copies.py)
step fetch; ./unixnu fetch sm7675 xnu libplatform libdispatch AvailabilityVersions libpthread corecrypto-2023 IOStorageFamily -D $D
(cd $D; python3 drivers/Ath12kWifi/tools/fetch-sources.py; python3 drivers/QcomIris/tools/fetch-sources.py)
./unixnu ipsw fetch -D $D
step bootstrap; ./unixnu defconfig bootstrap_defconfig -D $D; MAKEFLAGS=-k ./unixnu build kernel --skip-prelink -D $D
BS=$(st); test -f "$BS/kernel/kernel.macho"
step tree; ./unixnu defconfig uke-macos_defconfig -D $D; ./unixnu tree -D $D; OUT=$(st); echo "$OUT"
for dir in "$OUT/tree/build/xnu-prelink" "$OUT/tree/build/native-prelink"; do mkdir -p "$dir"
 for n in native-owner-mobile-graphics-candidate native-owner-ufs-cpu-desktop-v9-hid-init-candidate; do cp "$BS/kernel/kernel.macho" "$dir/$n.macho"; cp "$BS/kernel/kernel.json" "$dir/$n.json"; done; done
mkdir -p "$OUT/tree/build/xnu/checkpoints/native-4k-user-abi"; cp "$BS/kernel/kernel.macho" "$OUT/tree/build/xnu/checkpoints/native-4k-user-abi/kernel.macho"
step target; MAKEFLAGS=-k ./unixnu build kernel -D $D
step done; shasum -a 256 "$OUT/kernel/kernel.macho"; strings -a "$OUT/kernel/kernel.macho" | grep -E 'no (unixnu|userdata) partition'
