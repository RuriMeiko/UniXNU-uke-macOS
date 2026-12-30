// SPDX-License-Identifier: BSD-2-Clause-Patent
// pad7-perfd: lightweight thermal-aware adaptive refresh (120/144 Hz) and SM7675 governor daemon for Xiaomi Pad 7.
// Reads mode from /var/db/pad7-tune/perf-mode (auto|cool|balanced|max), publishes status to /tmp/pad7_perf_state.json.
// Also keeps the display at the color temperature in /var/db/pad7-tune/cct (0 = as it is, 3000..8000 K). Both files belong to the user
// of the tablet, so the menu bar app changes them without a password; what is read from them is checked here.
//   pad7-perfd [--dry-run] [--once]
//
// Build on macOS:
//   clang -arch arm64 -mmacosx-version-min=26.0 -O2 -Wall -Wextra -o pad7-perfd pad7-perfd.c \
//     -framework CoreFoundation -framework IOKit
#include "pad7_perf_policy.h"

#include <CoreFoundation/CoreFoundation.h>
#include <IOKit/IOKitLib.h>
#include <IOKit/ps/IOPSKeys.h>
#include <IOKit/ps/IOPowerSources.h>
#include <errno.h>
#include <notify.h>
#include <signal.h>
#include <stdio.h>
#include <sys/stat.h>
#include <sys/sysctl.h>
#include <time.h>
#include <unistd.h>

static const char *kModeFile  = "/var/db/pad7-tune/perf-mode";
static const char *kCctFile   = "/var/db/pad7-tune/cct";
static const char *kStateJson = "/tmp/pad7_perf_state.json";
static volatile sig_atomic_t gRunning = 1;

static void onSignal(int sig) {
    if (sig == SIGTERM || sig == SIGINT) gRunning = 0;
}

static uint64_t nowMs(void) {
    struct timespec ts;
    clock_gettime(CLOCK_MONOTONIC, &ts);
    return (uint64_t)ts.tv_sec * 1000ull + (uint64_t)ts.tv_nsec / 1000000ull;
}

static int readIntSysctl(const char *name, int *out) {
    size_t len = sizeof *out;
    return sysctlbyname(name, out, &len, NULL, 0);
}

// Compared with what the kernel has now, not with the last value written: pad7-tune.sh and a user at the shell write these too.
static void writeInt(const char *name, int value) {
    int now = 0;
    if (readIntSysctl(name, &now) == 0 && now != value) (void)sysctlbyname(name, NULL, NULL, &value, sizeof value);
}

// kern.unixnu_panel says which timing the panel runs; a kernel before daily28 answers kern.unixnu_panel_hz with the rate of the start.
static void writePanelHz(int hz) {
    char text[512] = {0};
    size_t len = sizeof text - 1;
    int now = 0;
    if (sysctlbyname("kern.unixnu_panel", text, &len, NULL, 0) == 0) now = pad7_parse_panel_hz(text);
    if (!now && readIntSysctl("kern.unixnu_panel_hz", &now) != 0) return;
    if (now != hz) (void)sysctlbyname("kern.unixnu_panel_hz", NULL, NULL, &hz, sizeof hz);
}

// Until the screen goes dark or lights up, or ms have passed. *state is the kernel's word for it, bit 0 = dark.
static void waitForScreen(uint32_t *state, uint32_t ms) {
    uint32_t ask[2] = {*state, ms};
    size_t len = sizeof *state;
    if (sysctlbyname("kern.unixnu_screen_wait", state, &len, ask, sizeof ask) != 0 && errno != EINTR) sleep(ms / 1000u);
}

static int32_t batteryTemperature(void) {
    int32_t dC = INT32_MIN;
    io_service_t battery = IOServiceGetMatchingService(kIOMainPortDefault, IOServiceMatching("IOPMPowerSource"));
    if (!battery) return dC;
    CFTypeRef t = IORegistryEntryCreateCFProperty(battery, CFSTR("Temperature"), NULL, 0);   // hundredths of a degree C
    int value = 0;
    if (t && CFGetTypeID(t) == CFNumberGetTypeID() && CFNumberGetValue(t, kCFNumberIntType, &value) && value > -4000 && value < 12000) dC = value / 10;
    if (t) CFRelease(t);
    IOObjectRelease(battery);
    return dC;
}

static void readPower(bool *onBattery, int32_t *battPct) {
    *onBattery = false;
    *battPct = -1;
    CFTypeRef info = IOPSCopyPowerSourcesInfo();
    if (!info) return;
    CFStringRef src = IOPSGetProvidingPowerSourceType(info);
    if (src && CFEqual(src, CFSTR(kIOPMBatteryPowerKey))) *onBattery = true;
    CFArrayRef list = IOPSCopyPowerSourcesList(info);
    if (list && CFArrayGetCount(list) > 0) {
        CFDictionaryRef d = IOPSGetPowerSourceDescription(info, CFArrayGetValueAtIndex(list, 0));
        if (d) {
            CFNumberRef cap = CFDictionaryGetValue(d, CFSTR(kIOPSCurrentCapacityKey));
            int pct = -1;
            if (cap && CFNumberGetValue(cap, kCFNumberIntType, &pct)) *battPct = pct;
        }
    }
    if (list) CFRelease(list);
    CFRelease(info);
}

// Pure IOKit HID idle time (nanoseconds -> seconds): works reliably in a root LaunchDaemon
// without connecting to WindowServer/CoreGraphics.
static uint32_t readHidIdleSeconds(void) {
    io_registry_entry_t hid = IOServiceGetMatchingService(kIOMainPortDefault, IOServiceMatching("IOHIDSystem"));
    if (!hid) return 0u;
    CFTypeRef prop = IORegistryEntryCreateCFProperty(hid, CFSTR("HIDIdleTime"), kCFAllocatorDefault, 0);
    IOObjectRelease(hid);
    if (!prop) return 0u;
    uint64_t ns = 0;
    if (CFGetTypeID(prop) == CFNumberGetTypeID()) {
        CFNumberGetValue((CFNumberRef)prop, kCFNumberSInt64Type, &ns);
    } else if (CFGetTypeID(prop) == CFDataGetTypeID() && CFDataGetLength((CFDataRef)prop) >= (CFIndex)sizeof(ns)) {
        CFDataGetBytes((CFDataRef)prop, CFRangeMake(0, sizeof(ns)), (UInt8 *)&ns);
    }
    CFRelease(prop);
    return (uint32_t)(ns / 1000000000ull);
}

static Pad7PerfMode readModeFile(void) {
    FILE *f = fopen(kModeFile, "r");
    if (!f) return PAD7_MODE_AUTO;
    char buf[32] = {0};
    if (!fgets(buf, sizeof buf, f)) buf[0] = 0;
    fclose(f);
    return pad7_parse_mode(buf);
}

static void applyCct(void) {
    FILE *f = fopen(kCctFile, "r");
    if (!f) return;   // never chosen: leave the kernel's own setting
    int kelvin = -1;
    if (fscanf(f, "%d", &kelvin) != 1) kelvin = -1;
    fclose(f);
    if (kelvin == 0 || (kelvin >= 3000 && kelvin <= 8000)) writeInt("kern.unixnu_dpu9_cct", kelvin);
}

// Read real macOS Low Power Mode state (powerd posts com.apple.system.lowpowermode = 0 or 1).
static bool readLowPowerMode(void) {
    static int tok = -1;
    if (tok < 0) {
        if (notify_register_check("com.apple.system.lowpowermode", &tok) != NOTIFY_STATUS_OK) {
            tok = -1;
            return false;
        }
    }
    uint64_t state = 0;
    if (notify_get_state(tok, &state) != NOTIFY_STATUS_OK) return false;
    return state != 0;
}

// Enable Qualcomm Iris VPU33 hardware video decode once on boot after userspace is up (never blocks kernel boot).
static void enableHardwareVideoOnce(void) {
    static bool tried = false;
    if (tried) return;
    tried = true;
    int vOn = 0;
    if (readIntSysctl("kern.unixnu_video_on", &vOn) == 0 && vOn == 0) {
        int one = 1;
        (void)sysctlbyname("kern.unixnu_video_on", NULL, NULL, &one, sizeof one);
    }
    int pv = 0;
    if (readIntSysctl("kern.vt_paravirt", &pv) == 0 && pv == 1) {
        int one = 1;
        (void)sysctlbyname("kern.vt_paravirt", NULL, NULL, &one, sizeof one);
    }
}

// Written when what it says has changed (whole degrees), not at every look: this loop never ends and the file is on the flash.
static void writeStateJson(const Pad7PerfInput *in, const Pad7PerfTarget *t) {
    static char last[128];
    char now[sizeof last], tmp[128];
    snprintf(now, sizeof now, "%d %d %d %d %d %d %d %d %d %d", (int)in->mode, t->panel_hz, (int)t->thermal, in->gpu_temp_dC / 10,
             in->batt_temp_dC / 10, in->batt_pct, in->on_battery | (in->screen_off << 1) | (in->low_power_mode << 2),
             t->cpu_cap_pct, t->cpu_eco, t->gpu_eco);
    if (!strcmp(now, last)) return;
    strcpy(last, now);
    snprintf(tmp, sizeof tmp, "%s.tmp", kStateJson);
    FILE *f = fopen(tmp, "w");
    if (!f) return;
    fprintf(f,
            "{\"mode\":\"%s\",\"panel_hz\":%d,\"thermal\":%d,\"gpu_temp_dC\":%d,\"batt_temp_dC\":%d,"
            "\"gpu_busy_pct\":%d,\"gpu_mhz\":%d,\"batt_pct\":%d,\"on_battery\":%s,"
            "\"screen_off\":%s,\"low_power_mode\":%s,\"touch_ms\":%d,\"frame_pct\":%d,\"hold_ms\":%d,"
            "\"cpu_cap_pct\":%d,\"cpu_eco\":%d,\"gpu_eco\":%d}\n",
            pad7_mode_name(in->mode), t->panel_hz, (int)t->thermal,
            in->gpu_temp_dC == INT32_MIN ? -999 : in->gpu_temp_dC,
            in->batt_temp_dC == INT32_MIN ? -999 : in->batt_temp_dC,
            in->gpu_busy_pct, in->gpu_mhz, in->batt_pct,
            in->on_battery ? "true" : "false", in->screen_off ? "true" : "false",
            in->low_power_mode ? "true" : "false",
            t->touch_ms, t->frame_pct, t->hold_ms,
            t->cpu_cap_pct, t->cpu_eco, t->gpu_eco);
    fclose(f);
    chmod(tmp, 0644);
    rename(tmp, kStateJson);
}

int main(int argc, char **argv) {
    bool dryRun = false, once = false;
    for (int i = 1; i < argc; ++i) {
        if (strcmp(argv[i], "-n") == 0 || strcmp(argv[i], "--dry-run") == 0) dryRun = true;
        if (strcmp(argv[i], "--once") == 0) once = true;
    }

    signal(SIGTERM, onSignal);
    signal(SIGINT, onSignal);
    signal(SIGHUP, SIG_IGN);

    Pad7PerfState st;
    pad7_perf_init(&st);
    uint32_t screen = ~0u;

    while (gRunning) {
        Pad7PerfInput in = {0};
        in.gpu_temp_dC = INT32_MIN;
        in.gpu_busy_pct = -1;
        in.gpu_mhz = -1;
        in.batt_pct = -1;
        in.batt_temp_dC = batteryTemperature();
        in.now_ms = nowMs();
        in.mode = readModeFile();

        char dcvs[256] = {0};
        size_t len = sizeof dcvs - 1;
        if (sysctlbyname("kern.unixnu_gpu_dcvs", dcvs, &len, NULL, 0) == 0) {
            pad7_parse_gpu_dcvs(dcvs, &in.gpu_temp_dC, &in.gpu_busy_pct, &in.gpu_mhz);
        }

        int screenOff = 0;
        if (readIntSysctl("kern.unixnu_screen_off", &screenOff) == 0) in.screen_off = screenOff != 0;
        readPower(&in.on_battery, &in.batt_pct);
        in.low_power_mode = readLowPowerMode();

        in.idle_sec = readHidIdleSeconds();

        const Pad7PerfTarget target = pad7_perf_step(&st, &in);
        if (!dryRun) {
            if (!once) enableHardwareVideoOnce();
            writeInt("kern.unixnu_sched_place", target.sched_place);
            writeInt("kern.unixnu_cpu_touch_ms", target.touch_ms);
            writeInt("kern.unixnu_cpu_frame_ms", target.frame_ms);
            writeInt("kern.unixnu_cpu_frame_pct", target.frame_pct);
            writeInt("kern.unixnu_cpu_hold_ms", target.hold_ms);
            writeInt("kern.unixnu_cpu_cap_pct", target.cpu_cap_pct);
            writeInt("kern.unixnu_cpu_eco", target.cpu_eco);
            writeInt("kern.unixnu_gpu_eco", target.gpu_eco);
            writePanelHz(target.panel_hz);
            applyCct();
        }
        if (once) {
            char gpu[16] = "?", batt[16] = "?";
            if (in.gpu_temp_dC != INT32_MIN) snprintf(gpu, sizeof gpu, "%.1f", in.gpu_temp_dC / 10.0);
            if (in.batt_temp_dC != INT32_MIN) snprintf(batt, sizeof batt, "%.1f", in.batt_temp_dC / 10.0);
            printf("mode %s%s: %d Hz, heat tier %d (GPU %s C, battery %s C), idle %u s, screen %s, battery %d%% %s\n"
                   "touch %d ms, drawing %d ms at %d%%, hold %d ms, cap %d%%, eco cpu=%d gpu=%d, placement %d%s\n",
                   pad7_mode_name(in.mode), in.low_power_mode ? " [LowPowerMode]" : "",
                   target.panel_hz, (int)target.thermal, gpu, batt, in.idle_sec,
                   in.screen_off ? "off" : "on", in.batt_pct, in.on_battery ? "discharging" : "plugged in",
                   target.touch_ms, target.frame_ms, target.frame_pct, target.hold_ms,
                   target.cpu_cap_pct, target.cpu_eco, target.gpu_eco,
                   target.sched_place, dryRun ? " (nothing written)" : "");
            return 0;
        }
        writeStateJson(&in, &target);
        // In the dark nothing here changes until the screen lights up, and then this wakes at once.
        waitForScreen(&screen, in.screen_off ? 60000u : 2000u);
    }
    return 0;
}
