// SPDX-License-Identifier: BSD-2-Clause-Patent
// What uke-screend (tools/screend) uses, root only for writing:
//   kern.unixnu_screen_mode        1: a short press of the power key only turns the screen off (UkeSleep.cpp)
//   kern.unixnu_screen_off         the screen's state; written when macOS changed its display by itself
//   kern.unixnu_screen_wait        written {state seen last, milliseconds}: waits for another state, then returns it
//   kern.unixnu_sleep_wake_after   seconds after which a system sleep ends by itself, 0 = never
//   kern.unixnu_sleep_stats        the last sleep: why it ended and how long it took
#include <sys/types.h>
#include <sys/sysctl.h>
#include <sys/errno.h>
#include <sys/kauth.h>
#include <libkern/libkern.h>
#include <stdint.h>
#include <stdbool.h>
#include "../drivers/ArmCpu/ArmCpuSleep.h"

extern bool uke_screen_is_off(void);
extern uint32_t uke_screen_mode(void);
extern int uke_screen_set_mode(uint32_t mode);
extern int uke_screen_set_off(bool off);
extern int uke_screen_wait(uint32_t seen, uint32_t timeout_ms, uint32_t *now);
extern void armcpu_sleep_set_wake_after(uint32_t seconds);
extern uint32_t armcpu_sleep_get_wake_after(void);
extern volatile struct armcpu_sleep_stats armcpu_sleep_stats;

enum { kMode, kOff, kWakeAfter };

static int uke_screen_int SYSCTL_HANDLER_ARGS {
#pragma unused(arg1)
    int value = arg2 == kMode ? (int)uke_screen_mode() : arg2 == kOff ? (uke_screen_is_off() ? 1 : 0) : (int)armcpu_sleep_get_wake_after();
    const int error = sysctl_handle_int(oidp, &value, 0, req);
    if (error || !req->newptr) return error;
    if (kauth_cred_getuid(kauth_cred_get()) != 0) return EPERM;
    if (arg2 == kWakeAfter) {
        if (value < 0 || value > 86400) return EINVAL;
        armcpu_sleep_set_wake_after((uint32_t)value);
        return 0;
    }
    if (value < 0 || value > 1) return EINVAL;
    return (arg2 == kMode ? uke_screen_set_mode((uint32_t)value) : uke_screen_set_off(value != 0)) ? ENXIO : 0;
}
SYSCTL_PROC(_kern, OID_AUTO, unixnu_screen_mode, CTLTYPE_INT | CTLFLAG_RW | CTLFLAG_LOCKED, NULL, kMode, uke_screen_int, "I", "");
SYSCTL_PROC(_kern, OID_AUTO, unixnu_screen_off, CTLTYPE_INT | CTLFLAG_RW | CTLFLAG_LOCKED, NULL, kOff, uke_screen_int, "I", "");
SYSCTL_PROC(_kern, OID_AUTO, unixnu_sleep_wake_after, CTLTYPE_INT | CTLFLAG_RW | CTLFLAG_LOCKED, NULL, kWakeAfter, uke_screen_int, "I", "");

static int uke_screen_wait_sysctl SYSCTL_HANDLER_ARGS {
#pragma unused(oidp, arg1, arg2)
    uint32_t ask[2] = {~0u, 1u}, now = 0;
    if (req->newptr) {
        if (kauth_cred_getuid(kauth_cred_get()) != 0) return EPERM;
        if (req->newlen != sizeof ask) return EINVAL;
        const int error = SYSCTL_IN(req, ask, sizeof ask);
        if (error) return error;
    }
    const int rc = uke_screen_wait(ask[0], ask[1], &now);
    return rc < 0 ? ENXIO : rc > 0 ? EINTR : SYSCTL_OUT(req, &now, sizeof now);
}
SYSCTL_PROC(_kern, OID_AUTO, unixnu_screen_wait, CTLTYPE_INT | CTLFLAG_RW | CTLFLAG_LOCKED, NULL, 0, uke_screen_wait_sysctl, "I", "");

static int uke_sleep_stats_sysctl SYSCTL_HANDLER_ARGS {
#pragma unused(oidp, arg1, arg2)
    char buf[200];
    uint64_t hz;
    __asm__ volatile("mrs %0, cntfrq_el0" : "=r"(hz));
    const int n = snprintf(buf, sizeof buf, "phase=%u entries=%u reason=%u intid=%u ms=%llu spurious=%u masked=%u unarmed=%u cpu_off_failures=%u",
        armcpu_sleep_stats.phase, armcpu_sleep_stats.entries, armcpu_sleep_stats.last_reason, armcpu_sleep_stats.last_intid,
        hz ? armcpu_sleep_stats.asleep_ticks * 1000 / hz : 0ULL, armcpu_sleep_stats.spurious, armcpu_sleep_stats.masked,
        armcpu_sleep_stats.unarmed, armcpu_sleep_stats.cpu_off_failures);
    return SYSCTL_OUT(req, buf, (n < (int)sizeof buf ? (size_t)n : sizeof buf - 1) + 1);
}
SYSCTL_PROC(_kern, OID_AUTO, unixnu_sleep_stats, CTLTYPE_STRING | CTLFLAG_RD | CTLFLAG_LOCKED, NULL, 0, uke_sleep_stats_sysctl, "A", "");
