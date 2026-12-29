#!/usr/bin/env python3
"""Host verification tests for Xiaomi Pad 7 ICC profile generator."""
from __future__ import annotations

import hashlib
import struct
import sys
import tempfile
from pathlib import Path

sys.path.insert(0, str(Path(__file__).resolve().parent))
import gen_pad7_icc as gen  # noqa: E402


def parse_icc(data: bytes) -> dict:
    assert len(data) >= 128, "ICC too short"
    size = struct.unpack_from(">I", data, 0)[0]
    assert size == len(data), f"size header {size} != actual {len(data)}"
    assert data[36:40] == b"acsp", "bad signature"
    assert data[12:16] == b"mntr", "not display class"
    assert data[16:20] == b"RGB ", "not RGB"
    assert data[20:24] == b"XYZ ", "not XYZ PCS"

    # Verify profile ID MD5
    stored_md5 = data[84:100]
    zeroed = bytearray(data)
    zeroed[44:48] = b"\x00" * 4
    zeroed[64:68] = b"\x00" * 4
    zeroed[84:100] = b"\x00" * 16
    assert stored_md5 == hashlib.md5(zeroed).digest(), "profile MD5 mismatch"

    count = struct.unpack_from(">I", data, 128)[0]
    tags = {}
    for i in range(count):
        off = 132 + i * 12
        sig = data[off : off + 4]
        toff, tsize = struct.unpack_from(">II", data, off + 4)
        assert toff % 4 == 0, f"unaligned tag {sig!r}"
        assert toff + tsize <= len(data), f"tag {sig!r} out of bounds"
        tags[sig] = data[toff : toff + tsize]
    return tags


def decode_xyz(tag: bytes) -> tuple[float, float, float]:
    assert tag[:4] == b"XYZ "
    x, y, z = struct.unpack_from(">iii", tag, 8)
    return (x / 65536.0, y / 65536.0, z / 65536.0)


def decode_sf32(tag: bytes):
    assert tag[:4] == b"sf32"
    vals = [v / 65536.0 for v in struct.unpack_from(">9i", tag, 8)]
    return (tuple(vals[0:3]), tuple(vals[3:6]), tuple(vals[6:9]))


def main() -> int:
    checks = 0
    qdcm_dir = Path("/work/uke-macos/rom/audio-display-port/display")
    for panel in ("0a", "0b"):
        meta = gen.load_qdcm_corners(panel, qdcm_dir if qdcm_dir.is_dir() else None)
        icc, info = gen.build_icc_v2(meta["name"], meta["r"], meta["g"], meta["b"])
        tags = parse_icc(icc)
        checks += 1

        for required in (b"desc", b"cprt", b"wtpt", b"chad", b"rXYZ", b"gXYZ", b"bXYZ", b"rTRC", b"gTRC", b"bTRC"):
            assert required in tags, f"missing tag {required!r}"
            checks += 1

        r = decode_xyz(tags[b"rXYZ"])
        g = decode_xyz(tags[b"gXYZ"])
        b = decode_xyz(tags[b"bXYZ"])
        wtpt = decode_xyz(tags[b"wtpt"])
        chad = decode_sf32(tags[b"chad"])

        # D50 primaries MUST sum to ICC PCS D50 white point
        for i in range(3):
            s = r[i] + g[i] + b[i]
            assert abs(s - gen.XYZ_D50[i]) < 2e-4, f"{panel} D50 sum[{i}]={s} vs {gen.XYZ_D50[i]}"
            checks += 1

        # Round-trip test: adapting Display P3 primaries into panel RGB via this ICC
        # must reproduce the exact QDCM `standard_P3` corner values!
        m_d50 = ((r[0], g[0], b[0]), (r[1], g[1], b[1]), (r[2], g[2], b[2]))
        m_panel_to_xyz = gen.mat3_mul(gen.mat3_inv(chad), m_d50)
        # Scale by wtpt/D65 luminance ratio back to P3 white
        m_xyz_to_panel = gen.mat3_inv(m_panel_to_xyz)
        m_p3_to_panel_rt = gen.mat3_mul(m_xyz_to_panel, gen.M_P3_TO_XYZ_D65)
        # Normalize against panel white scale (ratio of max component)
        expected = [
            [meta["r"][i] / 4095.0 for i in range(3)],
            [meta["g"][i] / 4095.0 for i in range(3)],
            [meta["b"][i] / 4095.0 for i in range(3)],
        ]
        # Each column of m_p3_to_panel_rt is proportional to expected corner (common white Y scale)
        scale = expected[2][2] / m_p3_to_panel_rt[2][2]
        for col in range(3):
            for row in range(3):
                got = m_p3_to_panel_rt[row][col] * scale
                exp = expected[col][row]
                assert abs(got - exp) < 1e-3, f"{panel} corner[{col}][{row}] got={got:.5f} exp={exp:.5f}"
                checks += 1

        # TRC monotonicity & endpoints
        trc = tags[b"rTRC"]
        assert trc[:4] == b"curv"
        n = struct.unpack_from(">I", trc, 8)[0]
        assert n == 1024
        pts = struct.unpack_from(f">{n}H", trc, 12)
        assert pts[0] == 0 and pts[-1] == 65535
        assert all(pts[i] <= pts[i + 1] for i in range(n - 1))
        checks += 3

        # Embedded constants must match live ROM JSON if present
        if qdcm_dir.is_dir():
            emb = gen.EMBEDDED_QDCM_P3_CORNERS[panel]
            assert meta["r"] == emb["r"] and meta["g"] == emb["g"] and meta["b"] == emb["b"]
            checks += 1

    # Smoke-test CLI generation into temp dir
    with tempfile.TemporaryDirectory() as td:
        for panel in ("0a", "0b"):
            meta = gen.load_qdcm_corners(panel, None)
            icc, _ = gen.build_icc_v2(meta["name"], meta["r"], meta["g"], meta["b"])
            p = Path(td) / meta["filename"]
            p.write_bytes(icc)
            assert p.stat().st_size > 2000
            checks += 1

    print(f"PASS pad7 ICC color calibration: {checks} checks (panels 0a Tianma & 0b CSOT)")
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
