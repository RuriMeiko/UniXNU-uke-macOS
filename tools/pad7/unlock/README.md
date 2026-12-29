# Pad 7 OPDUnlock (OPPO PIN / 9-Dot Pattern Lock Screen)

Safe deployment wrapper around the already-compiled `OPDUnlock` suite (`/work/uke-macos/apps/OPDUnlock/`):

- **Zero conflict with `uke-screend`**: writes `idle_display.json = {"mode":0}` so OPPO's `kern.opd2515.idle_display_*` monitor stays inert on Xiaomi Pad 7.
- **Fail-open touch handling**: `OPDUnlockSystem.h` returns cleanly when Goodix `0x27c6:0x9969` is absent; Pad 7's Novatek digitizer works in direct-touch mode natively.
- **USB SSH safety gate**: `pad7-unlock.sh enable` refuses to edit `AuthorizationDB` unless `sshd` is running and backs up `system.login.console` + `system.login.screensaver` first.

## Usage on Pad 7

```sh
# 1. Install daemon & plugin (does not modify AuthDB yet)
sudo sh pad7-unlock.sh install /path/to/OPDUnlock

# 2. Set your PIN or 9-dot pattern in OPDTouchControl (or opd-unlock-ctl)

# 3. Enable lock screen (keep USB SSH connected!)
sudo sh pad7-unlock.sh enable

# Emergency rollback over USB SSH if anything goes wrong:
sudo sh pad7-unlock.sh rollback
```
