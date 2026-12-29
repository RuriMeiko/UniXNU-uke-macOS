// SPDX-License-Identifier: BSD-2-Clause-Patent
// Pure C state machine for Xiaomi Pad 7 (SM7675) thermal-aware governor and 120/144 Hz refresh policy.
// Host-testable without macOS frameworks.
#pragma once
#include <stdbool.h>
#include <stdint.h>
#include <stdlib.h>
#include <string.h>

#ifdef __cplusplus
extern "C" {
#endif

typedef enum {
    PAD7_MODE_AUTO = 0,
    PAD7_MODE_COOL = 1,
    PAD7_MODE_BALANCED = 2,
    PAD7_MODE_MAX = 3,
} Pad7PerfMode;

typedef enum {
    PAD7_THERMAL_NORMAL = 0,
    PAD7_THERMAL_WARM = 1,
    PAD7_THERMAL_HOT = 2,
} Pad7ThermalTier;

typedef struct {
    int32_t gpu_temp_dC;     // tenths of a degree C (e.g. 642 = 64.2C), INT32_MIN if unavailable
    int32_t gpu_busy_pct;    // 0..100, -1 if unavailable
    int32_t gpu_mhz;         // MHz, -1 if unavailable
    int32_t batt_pct;        // 0..100, -1 if unknown
    int32_t batt_temp_dC;    // tenths of a degree C, INT32_MIN if unavailable
    bool on_battery;
    bool screen_off;
    uint32_t idle_sec;       // seconds since last HID user input
    uint64_t now_ms;         // monotonic milliseconds
    Pad7PerfMode mode;
} Pad7PerfInput;

typedef struct {
    int32_t panel_hz;        // 120 or 144
    int32_t touch_ms;
    int32_t frame_ms;
    int32_t frame_pct;
    int32_t hold_ms;
    int32_t sched_place;
    Pad7ThermalTier thermal;
} Pad7PerfTarget;

typedef struct {
    Pad7ThermalTier gpu, batt;   // each sensor's own tier: a hot moment of the die must not hold the battery's
    Pad7ThermalTier thermal;     // the higher of the two
    int32_t current_hz;
    uint64_t last_hz_change_ms;
    bool initialized;
} Pad7PerfState;

// Thermal thresholds in tenths of a degree C (with hysteresis so clocks never chatter).
// The case is what a hand feels, and it follows the battery (the largest term of Xiaomi's own case estimate), not the GPU die: the die
// passes 68 C within seconds of an animation and falls back as fast. So the battery decides, and the die only when it stays very hot.
enum {
    PAD7_BATT_WARM_ENTER = 400,  // 40.0 C
    PAD7_BATT_WARM_EXIT  = 385,
    PAD7_BATT_HOT_ENTER  = 430,  // 43.0 C
    PAD7_BATT_HOT_EXIT   = 415,
    PAD7_TEMP_WARM_ENTER = 820,  // 82.0 C
    PAD7_TEMP_WARM_EXIT  = 740,
    PAD7_TEMP_HOT_ENTER  = 880,  // 88.0 C, before the kernel cuts the clocks by itself at 90
    PAD7_TEMP_HOT_EXIT   = 800,
    PAD7_HZ_DWELL_MS     = 5000, // minimum ms between 120 <-> 144 switches
    PAD7_LOW_BATT_PCT    = 20,
    PAD7_SCHED_PLACE     = 59,   // kern.unixnu_sched_place: the core placement measured best (overview 76 fps against 65 with 3)
};

static inline void pad7_perf_init(Pad7PerfState *st) {
    memset(st, 0, sizeof *st);
    st->thermal = PAD7_THERMAL_NORMAL;
    st->current_hz = 120;
}

// Parses strings formatted by uke_gpu_dcvs_sysctl in package/UkeDpu9Sysctl.c:
//   "lvl=4 mhz=650 busy=42% active_floor=1 eff_top=6 temp=64.2C early_wakes=0 therm_caps=0"
static inline bool pad7_parse_gpu_dcvs(const char *s, int32_t *temp_dC, int32_t *busy_pct, int32_t *mhz) {
    if (!s || !*s) return false;
    bool any = false;
    if (temp_dC) *temp_dC = INT32_MIN;
    if (busy_pct) *busy_pct = -1;
    if (mhz) *mhz = -1;

    const char *p = strstr(s, "temp=");
    if (p && temp_dC) {
        p += 5;
        if (strncmp(p, "na", 2) != 0) {
            char *end = NULL;
            long whole = strtol(p, &end, 10);
            if (end && end != p) {
                long frac = 0;
                if (*end == '.' && end[1] >= '0' && end[1] <= '9') frac = end[1] - '0';
                *temp_dC = (int32_t)(whole < 0 ? whole * 10 - frac : whole * 10 + frac);
                any = true;
            }
        }
    }
    p = strstr(s, "busy=");
    if (p && busy_pct) {
        char *end = NULL;
        long v = strtol(p + 5, &end, 10);
        if (end && end != p + 5 && v >= 0 && v <= 100) { *busy_pct = (int32_t)v; any = true; }
    }
    p = strstr(s, "mhz=");
    if (p && mhz) {
        char *end = NULL;
        long v = strtol(p + 4, &end, 10);
        if (end && end != p + 4 && v >= 0 && v <= 3000) { *mhz = (int32_t)v; any = true; }
    }
    return any;
}

// Parses live panel refresh rate from kern.unixnu_panel ("line=477 ..." -> 144, "line=572 ..." -> 120).
static inline int32_t pad7_parse_panel_hz(const char *panel_str) {
    if (!panel_str) return 0;
    const char *p = strstr(panel_str, "line=");
    if (!p) return 0;
    char *end = NULL;
    long line = strtol(p + 5, &end, 10);
    if (!end || end == p + 5) return 0;
    if (line == 477) return 144;
    if (line == 572) return 120;
    return 0;
}

static inline Pad7PerfMode pad7_parse_mode(const char *text) {
    if (!text) return PAD7_MODE_AUTO;
    if (strncmp(text, "cool", 4) == 0) return PAD7_MODE_COOL;
    if (strncmp(text, "balanced", 8) == 0) return PAD7_MODE_BALANCED;
    if (strncmp(text, "max", 3) == 0) return PAD7_MODE_MAX;
    return PAD7_MODE_AUTO;
}

static inline const char *pad7_mode_name(Pad7PerfMode m) {
    switch (m) {
    case PAD7_MODE_COOL: return "cool";
    case PAD7_MODE_BALANCED: return "balanced";
    case PAD7_MODE_MAX: return "max";
    default: return "auto";
    }
}

// One sensor's next tier: a tier is entered at its enter threshold and left at its exit threshold. A sensor that cannot be read keeps it.
static inline Pad7ThermalTier pad7_tier(Pad7ThermalTier cur, int32_t dC, int32_t warm_in, int32_t warm_out, int32_t hot_in, int32_t hot_out) {
    if (dC == INT32_MIN) return cur;
    if (dC >= hot_in || (cur == PAD7_THERMAL_HOT && dC > hot_out)) return PAD7_THERMAL_HOT;
    if (dC >= warm_in || (cur >= PAD7_THERMAL_WARM && dC > warm_out)) return PAD7_THERMAL_WARM;
    return PAD7_THERMAL_NORMAL;
}

static inline Pad7ThermalTier pad7_update_thermal(Pad7PerfState *st, int32_t gpu_dC, int32_t batt_dC) {
    st->gpu = pad7_tier(st->gpu, gpu_dC, PAD7_TEMP_WARM_ENTER, PAD7_TEMP_WARM_EXIT, PAD7_TEMP_HOT_ENTER, PAD7_TEMP_HOT_EXIT);
    st->batt = pad7_tier(st->batt, batt_dC, PAD7_BATT_WARM_ENTER, PAD7_BATT_WARM_EXIT, PAD7_BATT_HOT_ENTER, PAD7_BATT_HOT_EXIT);
    return st->thermal = st->gpu > st->batt ? st->gpu : st->batt;
}

static inline Pad7PerfTarget pad7_perf_step(Pad7PerfState *st, const Pad7PerfInput *in) {
    pad7_update_thermal(st, in->gpu_temp_dC, in->batt_temp_dC);
    Pad7PerfTarget out = {120, 220, 80, 65, 80, PAD7_SCHED_PLACE, st->thermal};

    // Dark screen: drop boosts to floor so background ticks stay on E-cores and cool.
    if (in->screen_off) {
        out.panel_hz = 120;
        out.touch_ms = 0;
        out.frame_ms = 0;
        out.frame_pct = 20;
        out.hold_ms = 10;
        st->current_hz = 120;
        st->last_hz_change_ms = in->now_ms;
        st->initialized = true;
        return out;
    }

    const bool low_batt = in->on_battery && in->batt_pct >= 0 && in->batt_pct <= PAD7_LOW_BATT_PCT;
    int32_t want_hz = 120;

    switch (in->mode) {
    case PAD7_MODE_COOL:
        want_hz = 120;
        out.touch_ms = 120; out.frame_ms = 40; out.frame_pct = 45; out.hold_ms = 40;
        break;
    case PAD7_MODE_BALANCED:
        want_hz = 120;
        out.touch_ms = 220; out.frame_ms = 80; out.frame_pct = 65; out.hold_ms = 80;
        break;
    case PAD7_MODE_MAX:
        want_hz = (st->thermal == PAD7_THERMAL_HOT) ? 120 : 144;
        out.touch_ms = 350; out.frame_ms = 150; out.frame_pct = 85; out.hold_ms = 140;
        break;
    case PAD7_MODE_AUTO:
    default:
        // AUTO: 144 Hz while thermally comfortable; 120 Hz when warm or on a low battery. Not for want of input: this daemon looks every
        // two seconds, so the first touches after a pause would run at 120 Hz while the compositor paces itself for 144.
        if (st->thermal == PAD7_THERMAL_NORMAL && !low_batt) {
            want_hz = 144;
            out.touch_ms = 280; out.frame_ms = 110; out.frame_pct = 75; out.hold_ms = 100;
        } else if (low_batt) {
            want_hz = 120;
            out.touch_ms = 120; out.frame_ms = 40; out.frame_pct = 45; out.hold_ms = 40;
        } else {
            want_hz = 120;
            out.touch_ms = 200; out.frame_ms = 70; out.frame_pct = 60; out.hold_ms = 70;
        }
        break;
    }

    // Gentle thermal backoff prevents hitting abrupt hardware throttling.
    if (st->thermal == PAD7_THERMAL_WARM) {
        if (out.frame_pct > 55) out.frame_pct = 55;
        if (out.hold_ms > 50) out.hold_ms = 50;
        if (out.touch_ms > 180) out.touch_ms = 180;
    } else if (st->thermal == PAD7_THERMAL_HOT) {
        want_hz = 120;
        out.touch_ms = 80;
        out.frame_ms = 30;
        out.frame_pct = 35;
        out.hold_ms = 25;
    }

    // Anti-oscillation dwell for panel timing switches (immediate on first tick or HOT safety drop).
    if (!st->initialized || st->thermal == PAD7_THERMAL_HOT || want_hz == st->current_hz ||
        (in->now_ms >= st->last_hz_change_ms && (in->now_ms - st->last_hz_change_ms) >= PAD7_HZ_DWELL_MS)) {
        if (want_hz != st->current_hz) st->last_hz_change_ms = in->now_ms;
        st->current_hz = want_hz;
    }
    st->initialized = true;
    out.panel_hz = st->current_hz;
    return out;
}

#ifdef __cplusplus
}
#endif
