#!/usr/bin/env python3
"""Verify SSCPACK1 sensor registry pack for Xiaomi Pad 7 ADSP (package/SensorsPack.c)."""
from __future__ import annotations

import argparse
import hashlib
import struct
import sys
from pathlib import Path

MAGIC = b"SSCPACK1"
SSP_HEADER = 32
SSP_ENTRY = 24


def verify_pack_bytes(data: bytes) -> dict:
    if len(data) < SSP_HEADER:
        raise ValueError("file smaller than SSCPACK1 header")
    if data[:8] != MAGIC:
        raise ValueError(f"bad magic {data[:8]!r}, expected {MAGIC!r}")
    count, names_len, total, stored_sum, reserved = struct.unpack_from("<IIQII", data, 8)
    if reserved != 0:
        raise ValueError(f"non-zero reserved header word: {reserved:#x}")
    if count == 0 or names_len == 0:
        raise ValueError("empty entry or name table")
    if total != len(data):
        raise ValueError(f"header total {total} != actual file size {len(data)}")

    table_bytes = count * SSP_ENTRY + names_len
    if SSP_HEADER + table_bytes > len(data):
        raise ValueError("table + names exceed file size")

    table_region = data[SSP_HEADER : SSP_HEADER + table_bytes]
    calc_sum = sum(table_region) & 0xFFFFFFFF
    if calc_sum != stored_sum:
        raise ValueError(f"table checksum mismatch: calc={calc_sum:#x} stored={stored_sum:#x}")

    names_base = SSP_HEADER + count * SSP_ENTRY
    names_end = names_base + names_len
    entries = []
    prev_name: bytes | None = None
    for i in range(count):
        off, size, name_off, flags = struct.unpack_from("<QQII", data, SSP_HEADER + i * SSP_ENTRY)
        if name_off >= names_len:
            raise ValueError(f"entry {i} name_off {name_off} out of range")
        nul = data.find(b"\x00", names_base + name_off, names_end)
        if nul < 0:
            raise ValueError(f"entry {i} name not NUL-terminated")
        raw_name = data[names_base + name_off : nul]
        if prev_name is not None and raw_name <= prev_name:
            raise ValueError(f"entries not strictly sorted at {i}: {raw_name!r} <= {prev_name!r}")
        prev_name = raw_name
        if not (flags & 1):  # file entry
            if off < names_end or off + size > len(data):
                raise ValueError(f"entry {i} payload [{off}..{off+size}] out of bounds")
        entries.append((raw_name.decode("utf-8", errors="replace"), size, flags))

    lower_names = " ".join(n.lower() for n, _, _ in entries)
    sensors = {
        "als_or_cct": any(k in lower_names for k in ("als", "stk3", "tcs3", "light", "cct")),
        "imu_accel_gyro": any(k in lower_names for k in ("accel", "gyro", "bmi", "icm", "lsm")),
        "hall_or_mag": any(k in lower_names for k in ("hall", "ak09", "mag", "lid")),
    }
    return {
        "entries": count,
        "bytes": len(data),
        "sha256": hashlib.sha256(data).hexdigest(),
        "sensors": sensors,
        "sample": [n for n, _, f in entries if not (f & 1)][:6],
    }


def main() -> int:
    ap = argparse.ArgumentParser(description="Validate Xiaomi Pad 7 uke-sensors.pack (SSCPACK1).")
    ap.add_argument("pack", type=Path, nargs="?", default=Path("/work/uke-macos/rom/uke-sensors.pack"))
    args = ap.parse_args()
    info = verify_pack_bytes(args.pack.read_bytes())
    print(
        f"OK {args.pack.name}: {info['entries']} entries, {info['bytes']} B, "
        f"sha256={info['sha256'][:12]}.. sensors={info['sensors']}"
    )
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
