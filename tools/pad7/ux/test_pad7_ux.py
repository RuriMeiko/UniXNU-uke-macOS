#!/usr/bin/env python3
"""Host tests for Pad 7 11.2" Touch UX & HiDPI 1:1 Display Override."""
from __future__ import annotations

import plistlib
import struct
import subprocess
import sys
from pathlib import Path

DIR = Path(__file__).resolve().parent
sys.path.insert(0, str(DIR))
import gen_pad7_display_override as gen  # noqa: E402


def main() -> int:
    checks = 0
    # 1. Verify plist content and exact Pad 7 aspect ratio
    plist_path = DIR / "DisplayVendorID-55d8" / "DisplayProductID-1"
    assert plist_path.is_file(), f"missing {plist_path}"
    obj = plistlib.loads(plist_path.read_bytes())
    assert obj["DisplayVendorID"] == 0x55D8
    assert obj["DisplayProductID"] == 1
    assert obj["IOGFlags"] == 4
    checks += 3

    dw, dh, dflags = struct.unpack(">III", obj["default-resolution"])
    assert (dw, dh, dflags) == (1600, 1068, 0), f"bad default {dw}x{dh}"
    assert dw * 2 == 3200 and dh * 2 == 2136, "default must be exact 2x integer native 3200x2136"
    checks += 2

    native_ar = 3200 / 2136
    modes = obj["scale-resolutions"]
    assert len(modes) >= 3
    for raw in modes:
        w, h = struct.unpack(">II", raw)
        assert w > 0 and h > 0 and w % 2 == 0 and h % 2 == 0
        assert abs((w / h) - native_ar) < 0.002, f"aspect ratio drift for {w}x{h}"
        checks += 2

    # 2. Verify shell syntax and --dry-run paths of pad7-touch-ux.sh
    sh = DIR / "pad7-touch-ux.sh"
    subprocess.run(["sh", "-n", str(sh)], check=True)
    checks += 1

    out = subprocess.check_output(["sh", str(sh), "--dry-run", "apply", "--stage-manager", "--dock-autohide", "--dock-size", "56"], text=True)
    assert "NSTableViewDefaultSizeMode -int 3" in out
    assert "tilesize -int 56" in out
    assert "GloballyEnabled -bool true" in out
    assert "autohide -bool true" in out
    checks += 4

    out_r = subprocess.check_output(["sh", str(sh), "--dry-run", "reset"], text=True)
    assert "delete -g NSTableViewDefaultSizeMode" in out_r
    assert "GloballyEnabled -bool false" in out_r
    checks += 2

    out_o = subprocess.check_output(["sh", str(sh), "--dry-run", "install-override"], text=True)
    assert "DisplayVendorID-55d8/DisplayProductID-1" in out_o
    checks += 1

    print(f"PASS pad7 Touch UX & HiDPI override: {checks} checks")
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
