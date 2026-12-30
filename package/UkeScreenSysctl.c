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
#include <kern/kalloc.h>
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

//   kern.unixnu_battery_watch    1: battery and charger are read every 2 s (for 15 minutes), to measure what the tablet draws; 0: every minute
extern int uke_battery_watch(int want);   // want < 0 only asks
static int uke_battery_watch_sysctl SYSCTL_HANDLER_ARGS {
#pragma unused(oidp, arg1, arg2)
    int value = uke_battery_watch(-1), changed = 0;
    const int error = sysctl_io_number(req, value, sizeof value, &value, &changed);
    if (error || !changed) return error;
    if (kauth_cred_getuid(kauth_cred_get()) != 0) return EPERM;
    return uke_battery_watch(value != 0) < 0 ? ENXIO : 0;
}
SYSCTL_PROC(_kern, OID_AUTO, unixnu_battery_watch, CTLTYPE_INT | CTLFLAG_RW | CTLFLAG_LOCKED, NULL, 0, uke_battery_watch_sysctl, "I", "");

// The disk (drivers/ShengUfs/NativeUfs.cpp). Writing the first two switches while the disk is in use:
//   kern.unixnu_ufs_mcq        1: commands go through the controller's eight queues, 0: through its one request list
//   kern.unixnu_ufs_coherent   1: the controller's memory accesses see the CPU caches, 0: the driver cleans them around every transfer
//   kern.unixnu_ufs_spin       microseconds a waiting thread polls for its command before it sleeps until the interrupt, 0: sleeps at once
//   kern.unixnu_ufs_stats      what the driver has counted (native_ufs_stats_text), and the Data disk's requests, MiB and milliseconds
extern int native_ufs_mcq_get(void);
extern int native_ufs_mcq_set(int on);
extern int native_ufs_coherent_get(void);
extern int native_ufs_coherent_set(int on);
extern uint32_t native_ufs_get_spin(void);
extern void native_ufs_set_spin(uint32_t us);
extern uint32_t native_ufs_get_pipe(void);
extern void native_ufs_set_pipe(uint32_t v);
extern uint32_t native_ufs_get_chunk_kb(void);
extern void native_ufs_set_chunk_kb(uint32_t kb);
extern int native_ufs_get_desc_en(void);
extern void native_ufs_set_desc_en(int on);
extern void native_ufs_stats_text(char *out, size_t size);
extern void native_touch_stats_text(char *out, size_t size) __attribute__((weak_import));
extern volatile uint64_t native_data_io_reads, native_data_io_read_bytes, native_data_io_read_ticks;   // drivers/RamBlock
extern volatile uint64_t native_data_io_writes, native_data_io_write_bytes, native_data_io_write_ticks;

static int uke_ufs_switch_sysctl SYSCTL_HANDLER_ARGS {
#pragma unused(oidp, arg1)
    int on = arg2 == 2 ? native_ufs_get_desc_en() : arg2 ? native_ufs_coherent_get() : native_ufs_mcq_get(), changed = 0;
    const int error = sysctl_io_number(req, on, sizeof on, &on, &changed);
    if (error || !changed) return error;
    if (kauth_cred_getuid(kauth_cred_get()) != 0) return EPERM;
    if (arg2 == 2) { native_ufs_set_desc_en(on != 0); return 0; }
    return (arg2 ? native_ufs_coherent_set(on != 0) : native_ufs_mcq_set(on != 0)) ? EIO : 0;
}
SYSCTL_PROC(_kern, OID_AUTO, unixnu_ufs_mcq, CTLTYPE_INT | CTLFLAG_RW | CTLFLAG_LOCKED, NULL, 0, uke_ufs_switch_sysctl, "I", "");
SYSCTL_PROC(_kern, OID_AUTO, unixnu_ufs_coherent, CTLTYPE_INT | CTLFLAG_RW | CTLFLAG_LOCKED, NULL, 1, uke_ufs_switch_sysctl, "I", "");
SYSCTL_PROC(_kern, OID_AUTO, unixnu_ufs_desc, CTLTYPE_INT | CTLFLAG_RW | CTLFLAG_LOCKED, NULL, 2, uke_ufs_switch_sysctl, "I", "");

static int uke_ufs_tune_sysctl SYSCTL_HANDLER_ARGS {
#pragma unused(oidp, arg1)
    int v = arg2 == 0 ? (int)native_ufs_get_spin() : arg2 == 1 ? (int)native_ufs_get_pipe() : (int)native_ufs_get_chunk_kb(), changed = 0;
    const int error = sysctl_io_number(req, v, sizeof v, &v, &changed);
    if (error || !changed) return error;
    if (kauth_cred_getuid(kauth_cred_get()) != 0) return EPERM;
    if (arg2 == 0) {
        if (v < 0 || v > 10000) return EINVAL;
        native_ufs_set_spin((uint32_t)v);
    } else if (arg2 == 1) {
        if (v < 1 || v > 8) return EINVAL;
        native_ufs_set_pipe((uint32_t)v);
    } else {
        if (v < 64 || v > 1024) return EINVAL;
        native_ufs_set_chunk_kb((uint32_t)v);
    }
    return 0;
}
SYSCTL_PROC(_kern, OID_AUTO, unixnu_ufs_spin, CTLTYPE_INT | CTLFLAG_RW | CTLFLAG_LOCKED, NULL, 0, uke_ufs_tune_sysctl, "I", "");
SYSCTL_PROC(_kern, OID_AUTO, unixnu_ufs_pipe, CTLTYPE_INT | CTLFLAG_RW | CTLFLAG_LOCKED, NULL, 1, uke_ufs_tune_sysctl, "I", "");
SYSCTL_PROC(_kern, OID_AUTO, unixnu_ufs_chunk_kb, CTLTYPE_INT | CTLFLAG_RW | CTLFLAG_LOCKED, NULL, 2, uke_ufs_tune_sysctl, "I", "");

static int uke_ufs_stats_sysctl SYSCTL_HANDLER_ARGS {
#pragma unused(oidp, arg1, arg2)
    char buf[1200] = {0};
    uint64_t hz;
    __asm__ volatile("mrs %0, cntfrq_el0" : "=r"(hz));
    native_ufs_stats_text(buf, 1000);
    const size_t n = strlen(buf);
    snprintf(buf + n, sizeof buf - n, " data r=%llu/%lluM/%llums w=%llu/%lluM/%llums", native_data_io_reads, native_data_io_read_bytes >> 20,
        native_data_io_read_ticks * 1000 / hz, native_data_io_writes, native_data_io_write_bytes >> 20, native_data_io_write_ticks * 1000 / hz);
    return SYSCTL_OUT(req, buf, strlen(buf) + 1);
}
SYSCTL_PROC(_kern, OID_AUTO, unixnu_ufs_stats, CTLTYPE_STRING | CTLFLAG_RD | CTLFLAG_LOCKED, NULL, 0, uke_ufs_stats_sysctl, "A", "");

static int uke_touch_stats_sysctl SYSCTL_HANDLER_ARGS {
#pragma unused(oidp, arg1, arg2)
    char buf[512] = "absent";
    if (native_touch_stats_text) native_touch_stats_text(buf, sizeof buf);
    return SYSCTL_OUT(req, buf, strlen(buf) + 1);
}
SYSCTL_PROC(_kern, OID_AUTO, unixnu_touch_stats, CTLTYPE_STRING | CTLFLAG_RD | CTLFLAG_LOCKED, NULL, 0, uke_touch_stats_sysctl, "A", "");

// The video decoder (drivers/QcomIris/kernel/VtHost.cpp):
//   kern.unixnu_video_fps        frames a second kept of a layered HEVC stream such as the moving wallpapers, 0 = all
//   kern.unixnu_video_sessions   what it has done and the sessions it holds
extern volatile uint32_t vt_host_layer_fps;
extern int vt_host_report(char *buffer, uint32_t size);

static int uke_video_fps_sysctl SYSCTL_HANDLER_ARGS {
#pragma unused(arg1, arg2)
    int value = (int)vt_host_layer_fps;
    const int error = sysctl_handle_int(oidp, &value, 0, req);
    if (error || !req->newptr) return error;
    if (kauth_cred_getuid(kauth_cred_get()) != 0) return EPERM;
    if (value < 0 || value > 1000) return EINVAL;
    vt_host_layer_fps = (uint32_t)value;
    return 0;
}
SYSCTL_PROC(_kern, OID_AUTO, unixnu_video_fps, CTLTYPE_INT | CTLFLAG_RW | CTLFLAG_LOCKED, NULL, 0, uke_video_fps_sysctl, "I", "");

static int uke_video_sessions_sysctl SYSCTL_HANDLER_ARGS {
#pragma unused(oidp, arg1, arg2)
    char buf[1024];
    const int n = vt_host_report(buf, sizeof buf);
    buf[n] = 0;
    return SYSCTL_OUT(req, buf, (size_t)n + 1);
}
SYSCTL_PROC(_kern, OID_AUTO, unixnu_video_sessions, CTLTYPE_STRING | CTLFLAG_RD | CTLFLAG_LOCKED, NULL, 0, uke_video_sessions_sysctl, "A", "");

//   kern.unixnu_video_debug      the state of the video hardware and its firmware's last messages; writing {uint32} asks the firmware for
//                                these kinds of messages (1 errors, 2 fatal, 8 high)
extern int uke_video_report(char *buffer, uint32_t size);
extern int uke_video_debug_level(uint32_t level);

static int uke_video_debug_sysctl SYSCTL_HANDLER_ARGS {
#pragma unused(oidp, arg1, arg2)
    if (req->newptr) {
        uint32_t level = 0;
        if (kauth_cred_getuid(kauth_cred_get()) != 0) return EPERM;
        if (req->newlen != sizeof level) return EINVAL;
        int error = SYSCTL_IN(req, &level, sizeof level);
        if (!error) error = uke_video_debug_level(level);
        if (error) return error;
    }
    const uint32_t size = 4096;
    char *buf = kalloc_data(size, Z_WAITOK | Z_ZERO);
    if (!buf) return ENOMEM;
    const int n = uke_video_report(buf, size);
    const int error = SYSCTL_OUT(req, buf, (size_t)n + 1);
    kfree_data(buf, size);
    return error;
}
SYSCTL_PROC(_kern, OID_AUTO, unixnu_video_debug, CTLTYPE_OPAQUE | CTLFLAG_RW | CTLFLAG_LOCKED, NULL, 0, uke_video_debug_sysctl, "S", "");

//   kern.unixnu_video_on         1: macOS is offered the hardware decoders; 0: it decodes in software
extern volatile uint32_t vt_host_offered;
extern int uke_video_enable(void);
static int uke_video_on_sysctl SYSCTL_HANDLER_ARGS {
#pragma unused(oidp, arg1, arg2)
    int on = vt_host_offered != 0, changed = 0;
    int error = sysctl_io_number(req, on, sizeof on, &on, &changed);
    if (error || !changed) return error;
    if (on && (error = uke_video_enable())) return error;   // the first 1 starts the video hardware
    vt_host_offered = on != 0;
    return 0;
}
SYSCTL_PROC(_kern, OID_AUTO, unixnu_video_on, CTLTYPE_INT | CTLFLAG_RW | CTLFLAG_LOCKED, NULL, 0, uke_video_on_sysctl, "I", "");

//   kern.unixnu_video_tune       writing {uint32 root clock Hz, uint32 switches} sets the decoder core's clock (0: unchanged) and its
//                                bring-up switches (1 uncached mappings, 2 highest rail level, 8 no SMMU prefetch, 16 no NoC stall on error, 32 all video GCC branches, 64 no intra-frame collapse) while it is off
extern int uke_video_tune(uint32_t hz, uint32_t flags);
static int uke_video_tune_sysctl SYSCTL_HANDLER_ARGS {
#pragma unused(oidp, arg1, arg2)
    uint32_t value[2] = {0, 0};
    if (!req->newptr) return EINVAL;
    if (kauth_cred_getuid(kauth_cred_get()) != 0) return EPERM;
    if (req->newlen != sizeof value) return EINVAL;
    const int error = SYSCTL_IN(req, value, sizeof value);
    return error ? error : uke_video_tune(value[0], value[1]);
}
SYSCTL_PROC(_kern, OID_AUTO, unixnu_video_tune, CTLTYPE_OPAQUE | CTLFLAG_WR | CTLFLAG_LOCKED, NULL, 0, uke_video_tune_sysctl, "S", "");

//   kern.unixnu_video_peek       writing {uint32 offset, uint32 count} reads that many of the decoder core's registers (EBUSY: it is off)
extern int uke_video_peek(uint32_t offset, uint32_t count, uint32_t *out);
static int uke_video_peek_sysctl SYSCTL_HANDLER_ARGS {
#pragma unused(oidp, arg1, arg2)
    uint32_t want[2] = {0, 0}, words[64] = {0};
    if (!req->newptr) return EINVAL;
    if (kauth_cred_getuid(kauth_cred_get()) != 0) return EPERM;
    if (req->newlen != sizeof want) return EINVAL;
    int error = SYSCTL_IN(req, want, sizeof want);
    if (!error) error = uke_video_peek(want[0], want[1], words);
    return error ? error : SYSCTL_OUT(req, words, want[1] * sizeof words[0]);
}
SYSCTL_PROC(_kern, OID_AUTO, unixnu_video_peek, CTLTYPE_OPAQUE | CTLFLAG_RW | CTLFLAG_LOCKED, NULL, 0, uke_video_peek_sysctl, "S", "");

//   kern.unixnu_amp_vol          FS19xx hardware SmartPA reg 0x16 high byte (0..255; 255 = 0xffc0 = 0 dB Android ODM max, 223 = -12 dB)
extern uint32_t uke_audio_get_amp_vol(void) __attribute__((weak_import));
extern void uke_audio_set_amp_vol(uint32_t vol) __attribute__((weak_import));
static int uke_amp_vol_sysctl SYSCTL_HANDLER_ARGS {
#pragma unused(arg1, arg2)
    int value = uke_audio_get_amp_vol ? (int)uke_audio_get_amp_vol() : 255;
    const int error = sysctl_handle_int(oidp, &value, 0, req);
    if (error || !req->newptr) return error;
    if (kauth_cred_getuid(kauth_cred_get()) != 0) return EPERM;
    if (value < 0 || value > 255) return EINVAL;
    if (uke_audio_set_amp_vol) uke_audio_set_amp_vol((uint32_t)value);
    return 0;
}
SYSCTL_PROC(_kern, OID_AUTO, unixnu_amp_vol, CTLTYPE_INT | CTLFLAG_RW | CTLFLAG_LOCKED, NULL, 0, uke_amp_vol_sysctl, "I", "");
