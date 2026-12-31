# External Repository Patches for Xiaomi Pad 7 (`uke`, macOS 27.3 `26C5035r`)

These patches capture every modification made outside `UniXNU-uke-macOS` so any remote build machine can reproduce `daily45` / Master cleanly from public upstream repositories.

| Patch file | Upstream repo | Exact base commit | Purpose |
| --- | --- | --- | --- |
| `core-pad7.patch` | `TongHuaQWQ/UniXNU` (`macos`) | `daafee3` | `XNU_UBSAN_MINIMAL_RUNTIME` forwarding (`scripts/build-xnu-4k-baseline.sh`), M-cluster DT (`devicetree.py`), `kits/uke` include (`build-arm-driver.py`) |
| `darwinboot-pad7.patch` | `UniXNU/DarwinBoot` (submodule of `core`) | — | Pad 7 `vendor_boot` boot-args / EFI handoff adjustments |
| `genispi-dma-irq.patch` | `drivers/QcomGeniSpi` (submodule of `core`) | — | QUPv3 SE4 DMA IRQ (INTID 389) for low-CPU touch SPI transfers |
| `ramblock-zerocopy-4m.patch` | `drivers/RamBlock` (submodule of `core`) | — | Zero-copy 4 MiB pipelined storage path |
| `nativemetal-pad7.patch` | `UniXNU/NativeMetal` (`main`) | `2ff51c4` | Adreno 732 UBWC-UCHE coherency + Clean-before-Invalidate barriers, YCbCr RGB byte-budgeted pool (<=8 GB UMA), 8 perf commits from `night/integration` (`metallib` parse-once, constant lift, LRZ per-pass, GMEM preemption bin preamble, `tu_autotune` extended to A732, constant-memory shader specialization), macOS `com.apple.metalfe` shader cache probe |
| `oppo-touchcontrol-pad7.patch` | `GuangYiDing/OPPO-Pad-Mini-macOS-Release` (`main`) | `fa619d5` | `OPDTouchControl` v6 (`OPDHidBridge.mm` Pad 7 Report 3 touch + kernel HID Feature Report 7 virtual keyboard with Quartz fallback, `build_uke.sh` stable designated codesign, `OPDFocusMonitor.swift` v5 blocking Activity Monitor table & Chrome `AXGroup`/`AXWebArea` false popups) + `OPDUnlock` Liquid Glass localized lock screen (`OPDPinPadView.swift`) |

## Quick Remote Apply Example

```bash
# 1. Core + submodules
git clone -b macos https://github.com/TongHuaQWQ/UniXNU.git UniXNU
git -C UniXNU checkout daafee3 && git -C UniXNU apply /path/to/tools/pad7/patches/core-pad7.patch

# 2. NativeMetal (build with scripts/build-nativemetal-v2.py: Mesa --buildtype=release -O3 + SM7675 ISA + ThinLTO)
git clone https://github.com/UniXNU/NativeMetal.git NativeMetal
git -C NativeMetal checkout 2ff51c4 && git -C NativeMetal apply /path/to/tools/pad7/patches/nativemetal-pad7.patch

# 3. OPPO Pad Mini tablet apps (OPDTouchControl v6 + OPDUnlockPlugin)
git clone https://github.com/GuangYiDing/OPPO-Pad-Mini-macOS-Release.git oppo-apps
git -C oppo-apps checkout fa619d5 && git -C oppo-apps apply /path/to/tools/pad7/patches/oppo-touchcontrol-pad7.patch
```
