#!/usr/bin/env python3
"""Generate macOS SkyLight Display Override plist for Xiaomi Pad 7 (3200x2136 11.2" panel).

Matches the EDID published by drivers/GopFramebuffer/NativeLegacyDisplay.cpp:
  Manufacturer "UNX" -> DisplayVendorID 0x55d8 (21976)
  Product 1          -> DisplayProductID 0x0001 (1)

Default logical resolution is 1600x1068 (@2x -> exact 3200x2136 native 1:1 HiDPI,
zero non-integer scaling cost on WindowServer/Adreno 732), plus touch-friendly
and desktop-density HiDPI presets.
"""
from __future__ import annotations

import argparse
import plistlib
import struct
from pathlib import Path

VENDOR_ID = 0x55D8   # "UNX" (edid[8]=0x55, edid[9]=0xd8)
PRODUCT_ID = 0x0001  # edid[10]=0x01, edid[11]=0x00
NATIVE_W = 3200
NATIVE_H = 2136

# Logical default: 1600x1068 @2x = exact 3200x2136 1:1 pixels
DEFAULT_LOGICAL = (1600, 1068)

# Backing-store (2x) scale-resolutions in exact 3200:2136 (~3:2) aspect ratio:
#   3200x2136 -> 1600x1068 @2x (native 1:1, sharpest & lowest GPU overhead)
#   2880x1922 -> 1440x961  @2x (comfortable touch targets)
#   2560x1708 -> 1280x854  @2x (large tablet-first touch targets)
#   3840x2564 -> 1920x1282 @2x (extra desktop workspace for keyboard/mouse)
SCALE_BACKING_MODES = (
    (3200, 2136),
    (2880, 1922),
    (2560, 1708),
    (3840, 2564),
)


def build_override_dict() -> dict:
    return {
        "DisplayProductID": PRODUCT_ID,
        "DisplayVendorID": VENDOR_ID,
        "DisplayProductName": "Xiaomi Pad 7 11.2\" 3.2K P3",
        "IOGFlags": 4,
        "default-resolution": struct.pack(">III", DEFAULT_LOGICAL[0], DEFAULT_LOGICAL[1], 0),
        "scale-resolutions": [struct.pack(">II", w, h) for w, h in SCALE_BACKING_MODES],
    }


def main() -> int:
    ap = argparse.ArgumentParser(description="Generate Xiaomi Pad 7 macOS Display Override plist.")
    ap.add_argument("--out", type=Path, default=Path(__file__).resolve().parent / f"DisplayVendorID-{VENDOR_ID:x}")
    args = ap.parse_args()
    args.out.mkdir(parents=True, exist_ok=True)
    dst = args.out / f"DisplayProductID-{PRODUCT_ID:x}"
    data = plistlib.dumps(build_override_dict(), fmt=plistlib.FMT_XML, sort_keys=True)
    dst.write_bytes(data)
    print(f"Generated {dst} ({len(data)} B, default={DEFAULT_LOGICAL[0]}x{DEFAULT_LOGICAL[1]}@2x, {len(SCALE_BACKING_MODES)} HiDPI presets)")
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
