#!/bin/bash
# pack.sh NAME [extra kernel args...]: payload + vendor_boot for slot B
set -eu; name=$1; shift; cd /work/uke-macos/core
export UNIXNU_OUT=/work/uke-macos/out CLANG_BIN=/usr/lib/llvm-21/bin/ UNIXNU_DTB=$HOME/uke-backup/uefi-stock/live.fdt
export UNIXNU_UNIQUE_CHIP_ID=$(cat ~/.config/uke-pad7/chip-id)
extra=(); for a in "$@" bluetooth=0 gpu-metal=2 native-ufs-mcq=0 -v -uketextconsole; do extra+=("--kernel-arg=$a"); done
./unixnu build payload -D ${UKE_TREE:?} --uefi /work/uke-macos/uefi-uke --edk2 /work/uke-macos/out/feeds/mu_basecore-8f10084c --data-ramdisk /work/uke-macos/out/uke/macos-27.3-uke/uke-macos/runtime/data.dbr --gpu-addon /work/uke-macos/out/uke/macos-27.3-uke/uke-macos/runtime/template-addon.bin --owner-trust-cache /work/uke-macos/out/uke/macos-27.3-uke/uke-macos/runtime/owner-trust.bundle "${extra[@]}"
mkdir -p -m 700 /work/uke-macos/images; find /work/uke-macos/out/uke/macos-27.3-uke/uke-macos -maxdepth 3 -name '*.img' -newer /work/uke-macos/out/uke/macos-27.3-uke/uke-macos/runtime/data.dbr -size -200M -print
