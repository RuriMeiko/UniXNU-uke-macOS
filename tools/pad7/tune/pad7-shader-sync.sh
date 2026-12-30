#!/bin/sh
# SPDX-License-Identifier: BSD-2-Clause-Patent
# Bidirectional sync between persistent /private/var/ngpu IR3 shader store and WindowServer's writable air-v3 cache.
set -eu
PATH=/usr/bin:/bin:/usr/sbin:/sbin; export PATH
NGPU=/private/var/ngpu/NativeAdrenoMetal.cache/air-v3
VTMP=/private/var/tmp/NativeAdrenoMetal.cache/air-v3
mkdir -p "$NGPU" "$VTMP"
# Sync per-app & WindowServer caches -> persistent ngpu store
for src in "$VTMP" /var/folders/*/*/C/*/NativeAdrenoMetalV2-air-cache /var/folders/*/*/C/NativeAdrenoMetalV2-air-cache; do
  [ -d "$src" ] && cp -c -n -R "$src"/* "$NGPU"/ 2>/dev/null || true
done
# Seed persistent ngpu store -> WindowServer's writable air-v3 (0 cold misses across boots)
cp -c -n -R "$NGPU"/* "$VTMP"/ 2>/dev/null || true
chown -R _windowserver:_windowserver /private/var/tmp/NativeAdrenoMetal.cache 2>/dev/null || true
chmod -R a+rX /private/var/ngpu/NativeAdrenoMetal.cache /private/var/tmp/NativeAdrenoMetal.cache 2>/dev/null || true
