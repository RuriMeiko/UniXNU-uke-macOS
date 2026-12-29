#!/usr/bin/env python3
"""Generate ColorSync-compatible ICC v2.4 display profiles for Xiaomi Pad 7 (uke).

Derives the native panel primaries and white point directly from Xiaomi's factory
QDCM `standard_P3` 17x17x17 gamut LUT (`qdcm_decoded_0a.json` for Tianma 0a and
`qdcm_decoded_0b.json` for CSOT 0b). Falls back to the verified factory corner
constants when the ROM dump is not present on the build host.

Zero external dependencies; runs on Linux and macOS.
"""
from __future__ import annotations

import argparse
import hashlib
import json
import math
import struct
from pathlib import Path

# Standard Display P3 (D65) -> CIE XYZ (D65) matrix
M_P3_TO_XYZ_D65 = (
    (0.4865709486, 0.2656676932, 0.1982172852),
    (0.2289745641, 0.6917385218, 0.0792869141),
    (0.0000000000, 0.0451133819, 1.0439443689),
)

# ICC PCS illuminant D50 (exact ICC spec values)
XYZ_D50 = (0.96420288, 1.00000000, 0.82490540)

# Bradford cone response matrix and its inverse
M_BRADFORD = (
    (0.8951000, 0.2664000, -0.1614000),
    (-0.7502000, 1.7135000, 0.0367000),
    (0.0389000, -0.0685000, 1.0296000),
)

# Verified QDCM `standard_P3` mapFine corners (12-bit 0..4095) from uke OS3.0.305 ROM:
# each tuple is (R_out, G_out, B_out) at P3 corners (16,0,0), (0,16,0), (0,0,16).
EMBEDDED_QDCM_P3_CORNERS = {
    "0a": {
        "name": "Xiaomi Pad 7 (Tianma 0a Calibrated P3)",
        "filename": "XiaomiPad7-Tianma-0a.icc",
        "r": (4085, 0, 0),
        "g": (0, 4047, 0),
        "b": (42, 93, 4095),
    },
    "0b": {
        "name": "Xiaomi Pad 7 (CSOT 0b Calibrated P3)",
        "filename": "XiaomiPad7-CSOT-0b.icc",
        "r": (3908, 0, 0),
        "g": (58, 4095, 0),
        "b": (134, 0, 4095),
    },
}


def mat3_inv(m):
    a, b, c = m[0]
    d, e, f = m[1]
    g, h, i = m[2]
    det = a * (e * i - f * h) - b * (d * i - f * g) + c * (d * h - e * g)
    if abs(det) < 1e-12:
        raise ValueError("singular 3x3 matrix")
    return (
        ((e * i - f * h) / det, (c * h - b * i) / det, (b * f - c * e) / det),
        ((f * g - d * i) / det, (a * i - c * g) / det, (c * d - a * f) / det),
        ((d * h - e * g) / det, (b * g - a * h) / det, (a * e - b * d) / det),
    )


def mat3_mul(a, b):
    return tuple(
        tuple(sum(a[i][k] * b[k][j] for k in range(3)) for j in range(3))
        for i in range(3)
    )


def mat3_vec(a, v):
    return tuple(sum(a[i][k] * v[k] for k in range(3)) for i in range(3))


def bradford_adapt(src_white, dst_white):
    src_cone = mat3_vec(M_BRADFORD, src_white)
    dst_cone = mat3_vec(M_BRADFORD, dst_white)
    scale = (
        (dst_cone[0] / src_cone[0], 0.0, 0.0),
        (0.0, dst_cone[1] / src_cone[1], 0.0),
        (0.0, 0.0, dst_cone[2] / src_cone[2]),
    )
    return mat3_mul(mat3_inv(M_BRADFORD), mat3_mul(scale, M_BRADFORD))


def load_qdcm_corners(panel: str, qdcm_dir: Path | None):
    meta = dict(EMBEDDED_QDCM_P3_CORNERS[panel])
    if qdcm_dir is not None:
        src = qdcm_dir / f"qdcm_decoded_{panel}.json"
        if src.is_file():
            q = json.loads(src.read_text())
            lut = q["standard_P3"]["fields"]["PostBlendGamut"]["json"]["mapFine"]

            def at(r, g, b):
                return tuple(int(x) for x in lut[r + 17 * g + 289 * b].split(","))

            meta["r"] = at(16, 0, 0)
            meta["g"] = at(0, 16, 0)
            meta["b"] = at(0, 0, 16)
            meta["source"] = str(src)
            return meta
    meta["source"] = "embedded-qdcm-os3.0.305"
    return meta


def compute_panel_matrices(r_corner, g_corner, b_corner):
    """Invert P3->panel LUT corners to get native panel->XYZ(D65) and Bradford D50 matrix."""
    m_p3_to_panel = (
        (r_corner[0] / 4095.0, g_corner[0] / 4095.0, b_corner[0] / 4095.0),
        (r_corner[1] / 4095.0, g_corner[1] / 4095.0, b_corner[1] / 4095.0),
        (r_corner[2] / 4095.0, g_corner[2] / 4095.0, b_corner[2] / 4095.0),
    )
    m_panel_to_p3 = mat3_inv(m_p3_to_panel)
    m_raw = mat3_mul(M_P3_TO_XYZ_D65, m_panel_to_p3)
    w_raw = mat3_vec(m_raw, (1.0, 1.0, 1.0))
    scale = 1.0 / w_raw[1]
    m_panel_xyz = tuple(tuple(v * scale for v in row) for row in m_raw)
    wtpt = mat3_vec(m_panel_xyz, (1.0, 1.0, 1.0))
    chad = bradford_adapt(wtpt, XYZ_D50)
    m_d50 = mat3_mul(chad, m_panel_xyz)
    return m_panel_xyz, wtpt, chad, m_d50


def s15fixed16(val: float) -> int:
    return int(round(val * 65536.0))


def u16_srgb_trc_table(n: int = 1024) -> bytes:
    """Exact sRGB EOTF curve (matches Display P3 / Apple ColorSync TRC)."""
    entries = []
    for i in range(n):
        x = i / (n - 1)
        if x <= 0.04045:
            y = x / 12.92
        else:
            y = ((x + 0.055) / 1.055) ** 2.4
        entries.append(max(0, min(65535, int(round(y * 65535.0)))))
    return b"curv\x00\x00\x00\x00" + struct.pack(">I", n) + struct.pack(f">{n}H", *entries)


def tag_xyz(x: float, y: float, z: float) -> bytes:
    return b"XYZ \x00\x00\x00\x00" + struct.pack(">iii", s15fixed16(x), s15fixed16(y), s15fixed16(z))


def tag_sf32(matrix) -> bytes:
    flat = [s15fixed16(v) for row in matrix for v in row]
    return b"sf32\x00\x00\x00\x00" + struct.pack(">9i", *flat)


def tag_desc(text: str) -> bytes:
    ascii_bytes = text.encode("ascii") + b"\x00"
    # ICC v2 'desc' type: ASCII string + empty Unicode + empty ScriptCode (67 bytes)
    return (
        b"desc\x00\x00\x00\x00"
        + struct.pack(">I", len(ascii_bytes))
        + ascii_bytes
        + struct.pack(">II", 0, 0)
        + struct.pack(">HB", 0, 0)
        + b"\x00" * 67
    )


def tag_text(text: str) -> bytes:
    return b"text\x00\x00\x00\x00" + text.encode("ascii") + b"\x00"


def build_icc_v2(name: str, r_corner, g_corner, b_corner) -> tuple[bytes, dict]:
    m_xyz, wtpt, chad, m_d50 = compute_panel_matrices(r_corner, g_corner, b_corner)
    trc = u16_srgb_trc_table(1024)

    tags = [
        (b"desc", tag_desc(name)),
        (b"cprt", tag_text("UniXNU Pad 7 QDCM-derived profile (BSD-2-Clause-Patent)")),
        (b"wtpt", tag_xyz(*wtpt)),
        (b"chad", tag_sf32(chad)),
        (b"rXYZ", tag_xyz(m_d50[0][0], m_d50[1][0], m_d50[2][0])),
        (b"gXYZ", tag_xyz(m_d50[0][1], m_d50[1][1], m_d50[2][1])),
        (b"bXYZ", tag_xyz(m_d50[0][2], m_d50[1][2], m_d50[2][2])),
        (b"rTRC", trc),
        (b"gTRC", trc),
        (b"bTRC", trc),
    ]

    # Deduplicate identical payloads (rTRC/gTRC/bTRC share one table)
    header_size = 128
    table_size = 4 + 12 * len(tags)
    offset = header_size + table_size
    if offset % 4:
        offset += 4 - (offset % 4)

    payload_offsets: dict[bytes, tuple[int, int]] = {}
    body = bytearray()
    tag_entries = []
    for sig, data in tags:
        if data in payload_offsets:
            off, size = payload_offsets[data]
        else:
            off = offset + len(body)
            size = len(data)
            payload_offsets[data] = (off, size)
            body.extend(data)
            if len(body) % 4:
                body.extend(b"\x00" * (4 - (len(body) % 4)))
        tag_entries.append((sig, off, size))

    total_size = offset + len(body)
    header = bytearray(128)
    struct.pack_into(">I", header, 0, total_size)
    header[4:8] = b"appl"                      # Preferred CMM: Apple ColorSync
    struct.pack_into(">I", header, 8, 0x02400000)  # ICC v2.4.0
    header[12:16] = b"mntr"                    # Display device profile
    header[16:20] = b"RGB "                    # Color space
    header[20:24] = b"XYZ "                    # PCS
    struct.pack_into(">6H", header, 24, 2026, 12, 29, 0, 0, 0)
    header[36:40] = b"acsp"                    # Profile file signature
    header[40:44] = b"APPL"                    # Primary platform: Apple
    struct.pack_into(">I", header, 44, 0)      # Profile flags
    header[48:52] = b"UKE "                    # Manufacturer
    header[52:56] = b"PAD7"                    # Model
    struct.pack_into(">Q", header, 56, 0)      # Device attributes
    struct.pack_into(">I", header, 64, 0)      # Rendering intent: Perceptual
    struct.pack_into(">3i", header, 68, *(s15fixed16(v) for v in XYZ_D50))
    header[80:84] = b"UKE "                    # Creator

    table = bytearray(struct.pack(">I", len(tag_entries)))
    for sig, off, size in tag_entries:
        table.extend(sig + struct.pack(">II", off, size))
    while len(header) + len(table) < offset:
        table.append(0)

    profile = bytearray(header + table + body)
    # Profile ID (MD5 with flags, intent, and ID zeroed — already zero here)
    profile[84:100] = hashlib.md5(profile).digest()

    info = {
        "name": name,
        "bytes": len(profile),
        "wtpt_xy": (wtpt[0] / sum(wtpt), wtpt[1] / sum(wtpt)),
        "d50_sum": tuple(sum(row) for row in m_d50),
        "primaries_xy": {
            ch: (
                m_xyz[0][i] / (m_xyz[0][i] + m_xyz[1][i] + m_xyz[2][i]),
                m_xyz[1][i] / (m_xyz[0][i] + m_xyz[1][i] + m_xyz[2][i]),
            )
            for i, ch in enumerate(("R", "G", "B"))
        },
    }
    return bytes(profile), info


def main() -> int:
    ap = argparse.ArgumentParser(description="Generate Xiaomi Pad 7 ICC display profiles.")
    ap.add_argument("--out", type=Path, default=Path(__file__).resolve().parent / "profiles")
    ap.add_argument("--qdcm-dir", type=Path, default=Path("/work/uke-macos/rom/audio-display-port/display"))
    ap.add_argument("--panel", choices=("0a", "0b", "all"), default="all")
    args = ap.parse_args()

    args.out.mkdir(parents=True, exist_ok=True)
    panels = ("0a", "0b") if args.panel == "all" else (args.panel,)
    for p in panels:
        meta = load_qdcm_corners(p, args.qdcm_dir)
        icc, info = build_icc_v2(meta["name"], meta["r"], meta["g"], meta["b"])
        out_path = args.out / meta["filename"]
        out_path.write_bytes(icc)
        sha = hashlib.sha256(icc).hexdigest()[:12]
        print(
            f"{out_path.name}: {info['bytes']} B sha256={sha}.. source={meta['source']} "
            f"white=({info['wtpt_xy'][0]:.4f},{info['wtpt_xy'][1]:.4f}) "
            f"B=({info['primaries_xy']['B'][0]:.4f},{info['primaries_xy']['B'][1]:.4f})"
        )
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
