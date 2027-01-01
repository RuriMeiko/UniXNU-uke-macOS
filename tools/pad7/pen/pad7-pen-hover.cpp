// SPDX-License-Identifier: BSD-2-Clause-Patent
// pad7-pen-hover — Native Xiaomi Focus Pen (M80p, 8192 levels) & Focus Pen Pro (P81c, 16384 levels)
// decoder daemon for Xiaomi Pad 7 (uke) on macOS 27.
//
// Architecture (inspired by OPPO Pad Mini kDevStylus + Project-SunUEFI piano-pen-core):
//   - Reads raw Novatek NT36532 pen frames via kern.uke_pen_frame (sleeps in kernel when idle -> 0% CPU).
//   - Decodes sub-pixel X/Y, tiltX/tiltY, and contact distance via Apache-2.0 piano-pen-core.
//   - Optionally consumes BLE HID Report 5 pressure (VID 0x0022, PID 0x4d80 M80p / 0x5081 P81c)
//     for full 8192/16384-level pressure, with automatic panel-contact fallback when BLE is not paired.
//   - Submits decoded pen samples to kern.uke_pen_hover -> NativeHidInput (UsagePage 0x0d, Usage 0x02/0x20).

#include "../../../package/UkePenFrames.h"
#include "piano/piano-pen-core.h"

#include <CoreFoundation/CoreFoundation.h>
#include <IOKit/hid/IOHIDManager.h>
#include <mach/mach_time.h>
#include <sys/sysctl.h>

#include <algorithm>
#include <atomic>
#include <cerrno>
#include <csignal>
#include <cstdio>
#include <cstdlib>
#include <cstring>
#include <memory>
#include <mutex>
#include <thread>
#include <unistd.h>

namespace {

std::atomic<bool> gStopped{false};
void onSignal(int) { gStopped.store(true, std::memory_order_release); }

uint64_t continuousNs(const mach_timebase_info_data_t &tb) {
    return static_cast<uint64_t>(static_cast<__uint128_t>(mach_continuous_time()) * tb.numer / tb.denom);
}

// Optional BLE HID Report 5 pressure listener (0x0022:0x4d80 M80p, 0x0022:0x5081 P81c)
struct BlePressureState {
    std::mutex mu;
    piano_pen_core *core = nullptr;
    mach_timebase_info_data_t tb{};
    uint64_t lastPressureNs = 0;
    uint16_t lastPressure = 0;
    uint32_t reportCount = 0;
    uint8_t inputBuf[64]{};
};

void bleReportCallback(void *ctx, IOReturn result, void *, IOHIDReportType type,
                       uint32_t reportId, uint8_t *report, CFIndex length) {
    if (result != kIOReturnSuccess || type != kIOHIDReportTypeInput || !report || length <= 0) return;
    auto *st = static_cast<BlePressureState *>(ctx);
    if (!reportId && length >= 2) reportId = report[0];
    if (st->reportCount < 4) {
        std::fprintf(stderr, "[pad7-pen] BLE HID rx reportId=%u len=%ld b0=%02x b1=%02x b2=%02x\n",
                     reportId, (long)length, report[0], length > 1 ? report[1] : 0, length > 2 ? report[2] : 0);
    }
    if (reportId != 5u) return;
    uint8_t buf[15]{5};
    if (length == 15 && report[0] == 5) {
        std::memcpy(buf, report, 15);
    } else if (length == 14) {
        std::memcpy(buf + 1, report, 14);
    } else {
        return;
    }
    const uint64_t ns = continuousNs(st->tb);
    const uint16_t pressure = static_cast<uint16_t>(buf[1] | (static_cast<uint16_t>(buf[2]) << 8));
    std::lock_guard<std::mutex> lock(st->mu);
    if (st->core) {
        piano_pen_core_report5(st->core, buf, sizeof(buf), ns, nullptr, 0);
    }
    st->lastPressure = pressure;
    st->lastPressureNs = ns;
    if (++st->reportCount <= 4) {
        std::fprintf(stderr, "[pad7-pen] BLE Report5 #%u pressure=%u\n", st->reportCount, pressure);
    }
}

void bleDeviceMatched(void *ctx, IOReturn, void *, IOHIDDeviceRef dev) {
    auto *st = static_cast<BlePressureState *>(ctx);
    if (!dev || !st) return;
    IOHIDDeviceRegisterInputReportCallback(dev, st->inputBuf, sizeof(st->inputBuf), bleReportCallback, st);
    std::fprintf(stderr, "[pad7-pen] BLE Xiaomi Focus Pen HID attached\n");
}

void runBleListener(BlePressureState *st) {
    IOHIDManagerRef mgr = IOHIDManagerCreate(kCFAllocatorDefault, kIOHIDOptionsTypeNone);
    if (!mgr) return;
    const int vid = 0x0022;
    const int pids[2] = {0x4d80, 0x5081}; // M80p Focus Pen, P81c Focus Pen Pro
    CFMutableArrayRef arr = CFArrayCreateMutable(kCFAllocatorDefault, 2, &kCFTypeArrayCallBacks);
    for (int pid : pids) {
        CFMutableDictionaryRef d = CFDictionaryCreateMutable(kCFAllocatorDefault, 2,
            &kCFTypeDictionaryKeyCallBacks, &kCFTypeDictionaryValueCallBacks);
        CFNumberRef vn = CFNumberCreate(kCFAllocatorDefault, kCFNumberIntType, &vid);
        CFNumberRef pn = CFNumberCreate(kCFAllocatorDefault, kCFNumberIntType, &pid);
        CFDictionarySetValue(d, CFSTR(kIOHIDVendorIDKey), vn);
        CFDictionarySetValue(d, CFSTR(kIOHIDProductIDKey), pn);
        CFArrayAppendValue(arr, d);
        CFRelease(vn); CFRelease(pn); CFRelease(d);
    }
    IOHIDManagerSetDeviceMatchingMultiple(mgr, arr);
    CFRelease(arr);
    IOHIDManagerRegisterDeviceMatchingCallback(mgr, bleDeviceMatched, st);
    IOHIDManagerScheduleWithRunLoop(mgr, CFRunLoopGetCurrent(), kCFRunLoopDefaultMode);
    IOHIDManagerOpen(mgr, kIOHIDOptionsTypeNone);
    while (!gStopped.load(std::memory_order_acquire)) {
        CFRunLoopRunInMode(kCFRunLoopDefaultMode, 0.5, false);
    }
    IOHIDManagerClose(mgr, kIOHIDOptionsTypeNone);
    CFRelease(mgr);
}

bool setKernelPenMode(uint32_t mode) {
    int rc = sysctlbyname(UKE_PEN_MODE_SYSCTL, nullptr, nullptr, &mode, sizeof(mode));
    if (rc != 0) {
        std::fprintf(stderr, "[pad7-pen] sysctl %s=%u failed: %s\n", UKE_PEN_MODE_SYSCTL, mode, std::strerror(errno));
        return false;
    }
    return true;
}

uint16_t mapCoord(int32_t v, int32_t maxV) {
    if (v <= 0) return 0;
    if (v >= maxV) return 32767;
    return static_cast<uint16_t>((static_cast<int64_t>(v) * 32767 + maxV / 2) / maxV);
}

int16_t clampTilt(int32_t t) {
    if (t < -60) return -60;
    if (t > 60) return 60;
    return static_cast<int16_t>(t);
}

} // namespace

int main(int argc, char **argv) {
    const char *iniPath = "/usr/local/share/pad7/calibration-uke.ini";
    int vendor = 1;           // 1 = M80p Xiaomi Focus Pen (8192 levels), 3 = P81c Focus Pen Pro (16384 levels)
    uint32_t scanMode = 1;    // 1 = M80p, 2 = M81, 3 = P81c
    int contactDist = 180;    // Fallback raw_distance threshold for tip contact when BLE pressure is absent
    bool verbose = false;

    for (int i = 1; i < argc; ++i) {
        if (!std::strcmp(argv[i], "--ini") && i + 1 < argc) iniPath = argv[++i];
        else if (!std::strcmp(argv[i], "--vendor") && i + 1 < argc) vendor = std::atoi(argv[++i]);
        else if (!std::strcmp(argv[i], "--mode") && i + 1 < argc) scanMode = static_cast<uint32_t>(std::atoi(argv[++i]));
        else if (!std::strcmp(argv[i], "--contact-dist") && i + 1 < argc) contactDist = std::atoi(argv[++i]);
        else if (!std::strcmp(argv[i], "--verbose")) verbose = true;
    }

    std::signal(SIGTERM, onSignal);
    std::signal(SIGINT, onSignal);

    mach_timebase_info_data_t tb{};
    if (mach_timebase_info(&tb) != KERN_SUCCESS || !tb.denom) return 1;

    char err[192]{};
    constexpr uint64_t kPressureMaxAgeNs = 120000000ull; // 120 ms
    std::unique_ptr<piano_pen_core, decltype(&piano_pen_core_destroy)> owned(
        piano_pen_core_create(iniPath, vendor, PIANO_PEN_PORTRAIT, kPressureMaxAgeNs, err, sizeof(err)),
        piano_pen_core_destroy);
    if (!owned) {
        std::fprintf(stderr, "[pad7-pen] calibration load failed (%s): %s\n", iniPath, err);
        return 1;
    }
    piano_pen_info info{};
    if (piano_pen_core_info(owned.get(), &info) != 0 || info.x_max <= 0 || info.y_max <= 0) {
        std::fprintf(stderr, "[pad7-pen] invalid piano_pen_info\n");
        return 1;
    }

    std::fprintf(stderr, "[pad7-pen] ready vendor=%d (%s, pressure_max=%d) scan_mode=%u bounds=%dx%d\n",
                 vendor, vendor == 1 ? "M80p Focus Pen" : "P81c Focus Pen Pro",
                 info.pressure_max, scanMode, info.x_max, info.y_max);

    if (scanMode > 0) setKernelPenMode(scanMode);

    BlePressureState bleState;
    bleState.core = owned.get();
    bleState.tb = tb;
    std::thread bleThread(runBleListener, &bleState);

    UkePenFrame frame{};
    UkePenHoverReport rep{};
    bool inRange = false;
    uint64_t lastValidNs = 0;
    uint32_t lastGen = 0;
    uint64_t decodedCount = 0;
    constexpr uint64_t kHoverTimeoutNs = 90000000ull; // 90 ms lift timeout

    auto publish = [&](bool range) {
        rep.in_range = range ? 1u : 0u;
        if (!range) {
            rep.tip_state = UKE_PEN_TIP_HOVER;
            rep.pressure = 0;
            rep.tilt_x = rep.tilt_y = 0;
        }
        int rc = sysctlbyname(UKE_PEN_HOVER_SYSCTL, nullptr, nullptr, &rep, sizeof(rep));
        if (rc == 0) inRange = range;
    };

    while (!gStopped.load(std::memory_order_acquire)) {
        size_t len = sizeof(frame);
        int rc = sysctlbyname(UKE_PEN_FRAME_SYSCTL, &frame, &len, nullptr, 0);
        const uint64_t nowNs = continuousNs(tb);

        if (rc != 0 || len <= offsetof(UkePenFrame, bytes)) {
            if (inRange && lastValidNs && nowNs > lastValidNs && (nowNs - lastValidNs) >= kHoverTimeoutNs) {
                publish(false);
                std::lock_guard<std::mutex> lock(bleState.mu);
                uke_pen_core_reset_position(owned.get());
                lastValidNs = 0;
            }
            if (rc != 0) usleep(50000);
            else if (!inRange) usleep(12000); // 0.0% idle CPU when pen is away; instant 0-sleep while hovering/drawing
            continue;
        }

        if (frame.version != UKE_PEN_FRAME_ABI || frame.length <= UKE_PEN_SPI_PREFIX ||
            frame.length > sizeof(frame.bytes)) {
            continue;
        }

        if (lastGen && frame.generation != lastGen) {
            if (inRange) publish(false);
            std::lock_guard<std::mutex> lock(bleState.mu);
            piano_pen_core_reset(owned.get());
            lastValidNs = 0;
        }
        lastGen = frame.generation;

        piano_pen_output out{};
        int decRc = 0;
        {
            std::lock_guard<std::mutex> lock(bleState.mu);
            decRc = piano_pen_core_process29(
                owned.get(),
                frame.bytes + UKE_PEN_SPI_PREFIX,
                frame.length - UKE_PEN_SPI_PREFIX,
                frame.continuous_ns,
                &out, err, sizeof(err));
        }

        static uint64_t rawFrames = 0;
        if (++rawFrames <= 10) {
            std::fprintf(stderr, "[pad7-pen] rawFrame #%llu len=%u seq=%u decRc=%d valid=0x%x err=%s\n",
                         (unsigned long long)rawFrames, frame.length, frame.sequence, decRc, out.valid,
                         decRc ? err : "ok");
        }

        if (decRc != 0 || !(out.valid & PIANO_PEN_COORDINATES_VALID)) {
            if (inRange && lastValidNs && nowNs > lastValidNs && (nowNs - lastValidNs) >= kHoverTimeoutNs) {
                publish(false);
                std::lock_guard<std::mutex> lock(bleState.mu);
                uke_pen_core_reset_position(owned.get());
                lastValidNs = 0;
            }
            continue;
        }

        // Portrait (x: 0..21359, y: 0..31999) -> Landscape normalized (X: 0..32767, Y: 0..32767)
        // matching TouchProbe/NativeHidInput's landscape panel orientation.
        const uint16_t lx = mapCoord(out.y, info.y_max);
        const uint16_t ly = mapCoord(info.x_max - out.x, info.x_max);
        int16_t ltx = 0, lty = 0;
        if (out.valid & PIANO_PEN_TILT_VALID) {
            ltx = clampTilt(out.tilt_y);
            lty = clampTilt(-out.tilt_x);
        }

        uint16_t pressure = 0;
        uint16_t tipState = UKE_PEN_TIP_HOVER;
        if (out.valid & PIANO_PEN_PRESSURE_VALID) {
            // Scale M80p (0..8191) or P81c (0..16383) to full HID Stylus range (0..16383)
            const int32_t scaled = (info.pressure_max > 0)
                ? static_cast<int32_t>((static_cast<int64_t>(std::max(0, out.pressure)) * 16383) / info.pressure_max)
                : 0;
            pressure = static_cast<uint16_t>(std::clamp(scaled, 0, 16383));
            tipState = (pressure > 0) ? UKE_PEN_TIP_CONTACT : UKE_PEN_TIP_HOVER;
        } else if (out.raw_pressure > 0) {
            const int32_t scaled = (info.pressure_max > 0)
                ? static_cast<int32_t>((static_cast<int64_t>(out.raw_pressure) * 16383) / info.pressure_max)
                : 4096;
            pressure = static_cast<uint16_t>(std::clamp(scaled, 512, 16383));
            tipState = UKE_PEN_TIP_CONTACT;
        } else if ((out.valid & PIANO_PEN_RAW_DISTANCE_VALID) && out.raw_distance <= contactDist) {
            // Panel-only fallback contact when BLE is not paired yet
            pressure = 6144;
            tipState = UKE_PEN_TIP_CONTACT;
        }

        rep.sequence = frame.sequence;
        rep.generation = frame.generation;
        rep.x = lx;
        rep.y = ly;
        rep.pressure = pressure;
        rep.tip_state = tipState;
        rep.tilt_x = ltx;
        rep.tilt_y = lty;
        publish(true);
        lastValidNs = nowNs;

        if (++decodedCount <= 5 || (verbose && (decodedCount & 63) == 0)) {
            std::fprintf(stderr, "[pad7-pen] #%llu x=%u y=%u tip=%u p=%u tilt=(%d,%d) dist=%d valid=0x%x\n",
                         (unsigned long long)decodedCount, lx, ly, tipState, pressure,
                         ltx, lty, out.raw_distance, out.valid);
        }
    }

    if (inRange) publish(false);
    setKernelPenMode(0);
    if (bleThread.joinable()) bleThread.join();
    return 0;
}
