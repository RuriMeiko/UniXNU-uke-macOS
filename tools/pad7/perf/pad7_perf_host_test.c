// SPDX-License-Identifier: BSD-2-Clause-Patent
// Linux/macOS host unit tests for pad7_perf_policy.h.
#include "pad7_perf_policy.h"
#include <stdio.h>
#include <stdlib.h>

static unsigned gChecks = 0;
#define CHECK(cond) do { \
    ++gChecks; \
    if (!(cond)) { fprintf(stderr, "FAIL line %d: %s\n", __LINE__, #cond); exit(1); } \
} while (0)

// The tier in force after one reading, from the tiers the two sensors were in
static Pad7ThermalTier tierAfter(Pad7ThermalTier gpu, Pad7ThermalTier batt, int32_t gpu_dC, int32_t batt_dC) {
    Pad7PerfState st;
    pad7_perf_init(&st);
    st.gpu = gpu; st.batt = batt;
    return pad7_update_thermal(&st, gpu_dC, batt_dC);
}

int main(void) {
    // 1. Parser tests (exact format emitted by package/UkeDpu9Sysctl.c)
    int32_t temp = 0, busy = 0, mhz = 0;
    CHECK(pad7_parse_gpu_dcvs(
        "lvl=4 mhz=650 busy=42% active_floor=1 eff_top=6 temp=64.2C early_wakes=0 therm_caps=0",
        &temp, &busy, &mhz));
    CHECK(temp == 642 && busy == 42 && mhz == 650);

    CHECK(pad7_parse_gpu_dcvs(
        "lvl=1 mhz=315 busy=0% active_floor=0 eff_top=6 temp=na early_wakes=0 therm_caps=0",
        &temp, &busy, &mhz));
    CHECK(temp == INT32_MIN && busy == 0 && mhz == 315);

    CHECK(!pad7_parse_gpu_dcvs("", &temp, &busy, &mhz));
    CHECK(pad7_parse_panel_hz("line=477 state=0 last=0 clk=600000kHz") == 144);
    CHECK(pad7_parse_panel_hz("line=572 state=0 last=0 clk=514000kHz") == 120);
    CHECK(pad7_parse_panel_hz("line=999 state=2") == 0);
    CHECK(pad7_parse_mode("cool\n") == PAD7_MODE_COOL);
    CHECK(pad7_parse_mode("balanced") == PAD7_MODE_BALANCED);
    CHECK(pad7_parse_mode("max") == PAD7_MODE_MAX);
    CHECK(pad7_parse_mode("auto") == PAD7_MODE_AUTO);
    CHECK(pad7_parse_mode("unknown") == PAD7_MODE_AUTO);

    // 2. AUTO mode: cool -> 144 Hz, active GPU (>=18%) -> 95% foreground boost, idle GPU -> 82% smooth hold
    Pad7PerfState st;
    pad7_perf_init(&st);
    Pad7PerfInput in = {
        .gpu_temp_dC = 550, .gpu_busy_pct = 20, .gpu_mhz = 500,
        .batt_pct = 80, .batt_temp_dC = 330, .on_battery = true, .screen_off = false,
        .idle_sec = 0, .now_ms = 1000, .mode = PAD7_MODE_AUTO,
    };
    Pad7PerfTarget t = pad7_perf_step(&st, &in);
    CHECK(t.panel_hz == 144 && t.thermal == PAD7_THERMAL_NORMAL && t.frame_pct == 95 && t.hold_ms == 350 && t.sched_place == 123);

    // The first touch after a pause (low GPU busy) must find 144 Hz and 82% smooth animation hold
    in.idle_sec = 600; in.now_ms = 6500; in.gpu_busy_pct = 5;
    t = pad7_perf_step(&st, &in);
    CHECK(t.panel_hz == 144 && t.frame_pct == 82 && t.hold_ms == 220);

    // 3. A GPU die at 70 C, as after any animation, changes nothing: the case is what counts
    in.idle_sec = 0; in.now_ms = 12000; in.gpu_temp_dC = 700;
    t = pad7_perf_step(&st, &in);
    CHECK(t.thermal == PAD7_THERMAL_NORMAL && t.panel_hz == 144);

    // Hysteresis on the battery: enter WARM at 43.5C, stay WARM at 42.0C, exit at 41.5C. The rate changes once in 5 s at most.
    in.now_ms = 14000; in.batt_temp_dC = 435;
    st.last_hz_change_ms = 12000;
    t = pad7_perf_step(&st, &in);
    CHECK(t.thermal == PAD7_THERMAL_WARM && t.panel_hz == 144);
    in.now_ms = 18000;
    t = pad7_perf_step(&st, &in);
    CHECK(t.thermal == PAD7_THERMAL_WARM && t.panel_hz == 120 && t.frame_pct <= 70);

    in.now_ms = 24000; in.batt_temp_dC = 420;
    t = pad7_perf_step(&st, &in);
    CHECK(t.thermal == PAD7_THERMAL_WARM && t.panel_hz == 120);

    in.now_ms = 30000; in.batt_temp_dC = 415;
    t = pad7_perf_step(&st, &in);
    CHECK(t.thermal == PAD7_THERMAL_NORMAL && t.panel_hz == 144);

    // One sensor that cannot be read leaves the decision to the other; without both the tier stays
    const Pad7ThermalTier N = PAD7_THERMAL_NORMAL, W = PAD7_THERMAL_WARM, H = PAD7_THERMAL_HOT;
    CHECK(tierAfter(N, N, INT32_MIN, 465) == H);
    CHECK(tierAfter(N, N, 900, INT32_MIN) == H);
    CHECK(tierAfter(N, W, INT32_MIN, INT32_MIN) == W);
    CHECK(tierAfter(N, H, 500, 446) == H);
    CHECK(tierAfter(N, H, 500, 445) == W);
    CHECK(tierAfter(N, H, 500, 330) == N);
    // A hot die that has cooled down leaves a battery at 42 C where it was: never warm
    CHECK(tierAfter(H, N, 700, 420) == N);
    CHECK(tierAfter(H, W, 700, 420) == W);

    // 4. HOT safety override: even MAX mode drops to 120 Hz immediately (bypassing dwell!)
    in.mode = PAD7_MODE_MAX; in.now_ms = 31000; in.gpu_temp_dC = 905;
    t = pad7_perf_step(&st, &in);
    CHECK(t.thermal == PAD7_THERMAL_HOT && t.panel_hz == 120 && t.frame_pct == 35 && t.touch_ms == 80);

    // Cooling down to 81C moves HOT -> WARM, then <=77C restores NORMAL -> 144 Hz in MAX
    in.now_ms = 36500; in.gpu_temp_dC = 810;
    t = pad7_perf_step(&st, &in);
    CHECK(t.thermal == PAD7_THERMAL_WARM && t.panel_hz == 144);

    in.now_ms = 42000; in.gpu_temp_dC = 620;
    t = pad7_perf_step(&st, &in);
    CHECK(t.thermal == PAD7_THERMAL_NORMAL && t.panel_hz == 144 && t.frame_pct == 95);

    // 5. Low battery <= 20% on battery caps AUTO to 120 Hz cool profile + eco; plugging AC restores 144 Hz
    in.mode = PAD7_MODE_AUTO; in.batt_pct = 18; in.on_battery = true; in.now_ms = 48000;
    t = pad7_perf_step(&st, &in);
    CHECK(t.panel_hz == 120 && t.frame_pct == 45 && t.cpu_eco == 1 && t.gpu_eco == 1 && t.cpu_cap_pct == 65);

    in.on_battery = false; in.now_ms = 54000;
    t = pad7_perf_step(&st, &in);
    CHECK(t.panel_hz == 144 && t.cpu_eco == 0 && t.gpu_eco == 0 && t.cpu_cap_pct == 100);

    // 5b. Real macOS Low Power Mode overrides even MAX mode immediately (bypassing Hz dwell) and enables SM7675 CPU/GPU eco
    in.mode = PAD7_MODE_MAX; in.low_power_mode = true; in.now_ms = 54500;
    t = pad7_perf_step(&st, &in);
    CHECK(t.panel_hz == 120 && t.cpu_eco == 1 && t.gpu_eco == 1 && t.cpu_cap_pct == 65 && t.frame_pct == 40);

    in.low_power_mode = false; in.now_ms = 60000;
    t = pad7_perf_step(&st, &in);
    CHECK(t.panel_hz == 144 && t.cpu_eco == 0 && t.gpu_eco == 0 && t.cpu_cap_pct == 100 && t.frame_pct == 95);

    // 6. Screen off immediately drops boosts to floor + full eco
    in.screen_off = true; in.now_ms = 61000;
    t = pad7_perf_step(&st, &in);
    CHECK(t.panel_hz == 120 && t.touch_ms == 0 && t.frame_ms == 0 && t.frame_pct == 20 && t.hold_ms == 10 && t.cpu_eco == 1 && t.gpu_eco == 1 && t.cpu_cap_pct == 50);

    printf("PASS pad7_perf_policy host tests: %u checks\n", gChecks);
    return 0;
}
