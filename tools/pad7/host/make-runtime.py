#!/usr/bin/env python3
"""Runtime package for the first boot: NativeAdrenoMetalV2, the boot shim, no Bluetooth services. Run on macOS."""
import json, os, struct, subprocess, sys, zlib
from pathlib import Path
B = Path.home() / 'uke-macos-build'; TREE = B / 'UniXNU/out/uke/macos-27.3-uke/uke-macos/tree'; OUT = B / 'runtime'
sys.path.insert(0, str(TREE / 'scripts')); os.chdir(TREE)
import importlib.util
spec = importlib.util.spec_from_file_location('rt', TREE / 'scripts/build-boot-runtime.py'); rt = importlib.util.module_from_spec(spec); spec.loader.exec_module(rt)
OUT.mkdir(exist_ok=True); work = OUT / 'base'; subprocess.run(['rm', '-rf', str(work)], check=True); work.mkdir()
bundle = B / 'out-nmv2/NativeAdrenoMetalV2.bundle'
# build-nativemetal-v2.py writes gpu-build.json after signing, which breaks the seal: sign a copy again.
subprocess.run(['cp', '-R', str(bundle), str(work)], check=True); bundle = work / bundle.name
subprocess.run(['codesign', '--force', '--sign', '-', '--identifier', 'org.unixnu.NativeAdrenoMetalV2', str(bundle)], check=True)
subprocess.run(['codesign', '--verify', '--strict', str(bundle)], check=True)
pad = lambda b: b + bytes(-len(b) % 8)
files = [('GPUBundles/NativeAdrenoMetalV2.bundle/' + p.relative_to(bundle).as_posix(), 0o755 if p.parent.name == 'MacOS' else 0o644, p.read_bytes())
         for p in sorted(bundle.rglob('*')) if p.is_file()]
# The V2 binary looks for the first marker name (docs/BRINGUP-MACOS27-UKE-20261219.md 1.2).
files += [(f'GPUBundles/{n}.publish', 0o644, b'1\n') for n in ('NativeAdrenoMetal', 'NativeAdrenoMetalV2')]
body = b''
for name, mode, data in files:
    raw = name.encode() + b'\0'; z = zlib.compress(data, 9); body += struct.pack('<IIQQ', len(raw), mode, len(data), len(z)) + pad(raw) + pad(z)
base = work / 'gpu.bin'; base.write_bytes(b'NGPUADD2' + struct.pack('<IIQ', len(files), 0, 24 + len(body)) + body)
addon = rt.build_boot_shims(work, base)
# Wi-Fi: without org.unixnu.wifi.supplicant the radio never scans. Speakers: coreaudiod needs the ShengAudio HAL plug-in.
import plistlib
wifi = work / 'wifi'; [(wifi / d).mkdir(parents=True) for d in ('bin', 'etc/wifi', 'daemons')]
sup = wifi / 'bin/unixnu-wpa_supplicant'
subprocess.run(['cp', str(B / 'UniXNU-uke/drivers/Ath12kWifi/out/wpa-macos/bin/wpa_supplicant'), str(sup)], check=True); sup.chmod(0o755)
subprocess.run(['codesign', '--force', '--sign', '-', '--pagesize', '16384', '--identifier', 'org.unixnu.wifi.supplicant', str(sup)], check=True)
subprocess.run(['codesign', '--verify', '--strict', str(sup)], check=True)
(wifi / 'etc/wifi/wpa_supplicant.conf').write_text('# Networks arrive from the native Wi-Fi control channel.\nap_scan=1\n')
(wifi / 'daemons/org.unixnu.wifi.supplicant.plist').write_bytes(plistlib.dumps({'Label': 'org.unixnu.wifi.supplicant',
    'ProgramArguments': ['/private/var/ngpu/bin/unixnu-wpa_supplicant', '-Dsheng', '-ien0', '-c/private/var/ngpu/etc/wifi/wpa_supplicant.conf', '-q'],
    'RunAtLoad': True, 'KeepAlive': True, 'ThrottleInterval': 3, 'UserName': 'root', 'Umask': 0o77, 'ProcessType': 'Interactive',
    'StandardOutPath': '/var/log/unixnu-wifi.log', 'StandardErrorPath': '/var/log/unixnu-wifi.log'}))
full = work / 'full.bin'
rt.script('addon-add-dir.py', addon, full, 'bin', wifi / 'bin', 'etc/wifi', wifi / 'etc/wifi', 'Library/LaunchDaemons', wifi / 'daemons',
          'Library/Audio/Plug-Ins/HAL/ShengAudio.driver', B / 'audio-out/ShengAudio.driver')
addon = full
seed = B.parent / 'uke-macos-seed/data.dbr'; stand_in = not seed.is_file()
if stand_in: seed = work / 'seed-pending'; seed.write_bytes(b'')   # the builder only passes the seed path through
req = dict(output=str(OUT), data_ramdisk=str(seed), init_data=False, gpu_addon=str(addon), gpu_addon_enabled=True, trust_cache=None,
           target='macos27', build='26C5035r', data_gib=110, device=str(B / 'UniXNU-uke'), tree=str(TREE),
           trust_modules=[str(p) for p in map(Path, sys.argv[1:])])
(OUT / 'request.json').write_text(json.dumps(req)); subprocess.run([sys.executable, str(TREE / 'scripts/build-boot-runtime.py'), '--request', str(OUT / 'request.json')], check=True)
r = json.loads((OUT / 'generated.json').read_text()); print(r)
