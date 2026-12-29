#!/usr/bin/env python3
"""Host tests for SSCPACK1 uke-sensors.pack verifier and installer."""
from __future__ import annotations

import struct
import subprocess
import sys
import tempfile
from pathlib import Path

DIR = Path(__file__).resolve().parent
sys.path.insert(0, str(DIR))
import verify_sensors_pack as vsp  # noqa: E402


def make_pack(files: list[tuple[str, bytes]]) -> bytes:
    files = sorted(files, key=lambda kv: kv[0].encode())
    names = bytearray()
    name_offs = []
    for name, _ in files:
        name_offs.append(len(names))
        names.extend(name.encode() + b"\x00")
    data_base = vsp.SSP_HEADER + len(files) * vsp.SSP_ENTRY + len(names)
    entries = bytearray()
    payload = bytearray()
    for (name, content), noff in zip(files, name_offs):
        entries.extend(struct.pack("<QQII", data_base + len(payload), len(content), noff, 0))
        payload.extend(content)
    table_region = bytes(entries) + bytes(names)
    checksum = sum(table_region) & 0xFFFFFFFF
    total = vsp.SSP_HEADER + len(table_region) + len(payload)
    header = vsp.MAGIC + struct.pack("<IIQII", len(files), len(names), total, checksum, 0)
    return header + table_region + bytes(payload)


def main() -> int:
    checks = 0
    # 1. Verify synthetic valid pack
    valid = make_pack([("/vendor/etc/sensors/stk3bcx_als.json", b"{}"), ("/vendor/etc/sensors/icm4x6xx_accel.json", b"{}")])
    info = vsp.verify_pack_bytes(valid)
    assert info["entries"] == 2
    assert info["sensors"]["als_or_cct"] and info["sensors"]["imu_accel_gyro"]
    checks += 2

    # 2. Verify corruption rejection (bad magic, bad checksum, truncated)
    for bad in (b"BADMAGIC" + valid[8:], valid[:-1], valid[:32] + bytes([valid[32] ^ 1]) + valid[33:]):
        failed = False
        try:
            vsp.verify_pack_bytes(bad)
        except ValueError:
            failed = True
        assert failed, "corrupt pack unexpectedly accepted"
        checks += 1

    # 3. Verify real ROM uke-sensors.pack if available on host
    real_pack = Path("/work/uke-macos/rom/uke-sensors.pack")
    if real_pack.is_file():
        rinfo = vsp.verify_pack_bytes(real_pack.read_bytes())
        assert rinfo["entries"] > 10 and rinfo["bytes"] == real_pack.stat().st_size
        checks += 2

    # 4. Verify install-sensors.sh syntax and --dry-run
    sh = DIR / "install-sensors.sh"
    subprocess.run(["sh", "-n", str(sh)], check=True)
    with tempfile.TemporaryDirectory() as td:
        p = Path(td) / "uke-sensors.pack"
        p.write_bytes(valid)
        out = subprocess.check_output(["sh", str(sh), "--dry-run", "install", str(p)], text=True)
        assert "/private/var/root/uke-sensors.pack" in out
        checks += 2

    print(f"PASS pad7 ADSP sensor-pack verifier & installer: {checks} checks")
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
