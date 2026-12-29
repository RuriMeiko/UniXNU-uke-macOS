# Xiaomi Pad 7 (uke) dual boot: goals, state, tools

Android stays on slot A. macOS 27.3 (26C5035r) runs from slot B and the `unixnu` partition. Only `vendor_boot_b`, `boot_b` and `unixnu` are ever written.

## Goals, in the owner's order

| Goal | State on 2026-12-29 |
| --- | --- |
| Smooth | Mission Control about 43 frames/s with `kern.unixnu_sched_place=3`, 22 without (idle system, alternating runs) |
| Cool | GPU 58 to 65 °C at rest, up to 74 °C while animating; not tuned yet |
| Network over the USB cable | Works: NCM, about 33 MB/s, address and Internet from the computer |
| Unattended flashing | Works: `kern.unixnu_next_boot=1`, then restart, lands in fastboot |
| No Dynamic Island | In daily11; to be confirmed on the panel |
| Wi-Fi | Unreliable: most joins time out in the key handshake |
| 144 Hz | Not done; the panel is lit at 120 Hz by the firmware |
| Keyboard, lock screen, gestures | Built from the OPPO Pad Mini port, not installed |
| Speakers, cameras, Bluetooth, sleep, pen | Not done |

## Where a frame goes (WindowServer, Mission Control, 5 s sample)

The main thread is busy 69% of the time: about a quarter of that prepares layers, about a quarter encodes the drawing, and a sixth
waits for the GPU in `SLCADisplay::finish_external_update`. The vsync thread is blocked on a mutex 27% of the time.

## Layout

- `boot/`: runs on the tablet at every boot (packed into the GPU addon under `etc/ssh-debug`). `wifi-net.txt` (name, key), `key.pub` and `peers.txt` are private and not in git.
- `usbdesc/`: gives the USB controller its description, which configd does on iOS. Its CDHash must be in the owner trust bundle (`trust-append-module.py`).
- `host/`: pack, flash and connect from Linux. They need `PAD_SERIAL`, `PAD_WIFI`, `PAD_USER`, `UKE_TREE`.
- `mac/`: kernel and GPU builds on a Mac. `measure/`: A/B of the scheduler, frame profile.
- `patches/`: changes to the shared core, to DarwinBoot and to the OPPO touch keyboard, whose repositories are not ours.

## Taking new work from the other repositories

    git fetch upstream && git merge upstream/main        # TongHuaQWQ/UniXNU-uke-macOS
    git log --oneline upstream/main..HEAD                # what is ours, one goal per commit

The kernel changes are separate files under `patches/exp-16k`, listed last in `patches/xnu/series`, so upstream's series merges above them.
The OPPO port (GuangYiDing/OPPO-Pad-Mini-macOS-Release) targets the same 26C5035r build: its `text_fixups` apply when the original bytes match.
