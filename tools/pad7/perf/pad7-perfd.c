// SPDX-License-Identifier: BSD-2-Clause-Patent
// pad7-perfd: lightweight thermal-aware adaptive refresh (120/144 Hz) and SM7675 governor daemon for Xiaomi Pad 7.
// Reads mode from /var/db/pad7-tune/perf-mode (auto|cool|balanced|max), publishes status to /tmp/pad7_perf_state.json.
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
#include <signal.h>
#include <stdio.h>
#include <sys/stat.h>
#include <sys/sysctl.h>
#include <time.h>
#include <unistd.h>

static const char *kModeFile  = "/var/db/pad7-tune/perf-mode";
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

static void writeIntIfChanged(const char *name, int value, int *cached) {
    if (*cached == value) return;
    if (sysctlbyname(name, NULL, NULL, &value, sizeof value) == 0) *cached = value;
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

static void writeStateJson(const Pad7PerfInput *in, const Pad7PerfTarget *t) {
    char tmp[128];
    snprintf(tmp, sizeof tmp, "%s.tmp", kStateJson);
    FILE *f = fopen(tmp, "w");
    if (!f) return;
    fprintf(f,
            "{\"mode\":\"%s\",\"panel_hz\":%d,\"thermal\":%d,\"gpu_temp_dC\":%d,"
            "\"gpu_busy_pct\":%d,\"gpu_mhz\":%d,\"batt_pct\":%d,\"on_battery\":%s,"
            "\"screen_off\":%s,\"touch_ms\":%d,\"frame_pct\":%d,\"hold_ms\":%d}\n",
            pad7_mode_name(in->mode), t->panel_hz, (int)t->thermal,
            in->gpu_temp_dC == INT32_MIN ? -999 : in->gpu_temp_dC,
            in->gpu_busy_pct, in->gpu_mhz, in->batt_pct,
            in->on_battery ? "true" : "false", in->screen_off ? "true" : "false",
            t->touch_ms, t->frame_pct, t->hold_ms);
    fclose(f);
    chmod(tmp, 0644);
    rename(tmp, kStateJson);
}

int main(int argc, char **argv) {
    bool dryRun = false;
    for (int i = 1; i < argc; ++i) {
        if (strcmp(argv[i], "-n") == 0 || strcmp(argv[i], "--dry-run") == 0) dryRun = true;
    }

    signal(SIGTERM, onSignal);
    signal(SIGINT, onSignal);
    signal(SIGHUP, SIG_IGN);

    Pad7PerfState st;
    pad7_perf_init(&st);
    int curHz = -1, curTouch = -1, curFrameMs = -1, curFramePct = -1, curHold = -1, curPlace = -1;

    while (gRunning) {
        Pad7PerfInput in = {0};
        in.gpu_temp_dC = INT32_MIN;
        in.gpu_busy_pct = -1;
        in.gpu_mhz = -1;
        in.batt_pct = -1;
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

        in.idle_sec = readHidIdleSeconds();

        const Pad7PerfTarget target = pad7_perf_step(&st, &in);
        if (!dryRun) {
            writeIntIfChanged("kern.unixnu_sched_place", target.sched_place, &curPlace);
            writeIntIfChanged("kern.unixnu_cpu_touch_ms", target.touch_ms, &curTouch);
            writeIntIfChanged("kern.unixnu_cpu_frame_ms", target.frame_ms, &curFrameMs);
            writeIntIfChanged("kern.unixnu_cpu_frame_pct", target.frame_pct, &curFramePct);
            writeIntIfChanged("kern.unixnu_cpu_hold_ms", target.hold_ms, &curHold);
            writeIntIfChanged("kern.unixnu_panel_hz", target.panel_hz, &curHz);
        }
        writeStateJson(&in, &target);
        sleep(in.screen_off ? 5 : 2);
    }
    return 0;
}
