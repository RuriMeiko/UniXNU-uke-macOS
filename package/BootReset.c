// SPDX-License-Identifier: MIT
// SDAM reboot reason for the opt-in autoreset path and boot-loop fastboot guard.
#include <kern/locks.h>
#include <kern/thread.h>
#include <machine/machine_routines.h>
#include <string.h>
#include <IOKit/IOLib.h>
#include <kern/sched.h>
#include <pexpert/pexpert.h>
#include "BootResetCore.h"

// Uke stock vendor_boot.dts spmi0_bus and dtbo_0.dts restart_reason (SID 0, SDAM 0x7100, byte 0x48).
enum {SpmiCore = 0xc400000, SpmiCoreSize = 0x3000, SpmiObsrvr = 0xc440000, SpmiChnls = 0xc500000, SpmiCnfg = 0xc42d000, SpmiCnfgSize = 0x4000};
enum {PsciVersion = 0x84000000u, PsciFeatures = 0x8400000au, PsciSystemReset = 0x84000009u, PsciSystemReset2_32 = 0x84000012u,
      PsciSystemReset2_64 = 0xc4000012u};

static uint64_t psci(uint64_t fid, uint64_t a1) {
  register uint64_t x0 __asm__("x0") = fid, x1 __asm__("x1") = a1, x2 __asm__("x2") = 0, x3 __asm__("x3") = 0;
  __asm__ volatile("smc #0" : "+r"(x0), "+r"(x1), "+r"(x2), "+r"(x3) :: "memory", "x4", "x5", "x6", "x7", "x8", "x9", "x10", "x11", "x12", "x13",
                   "x14", "x15", "x16", "x17");
  return x0;
}

// Cache the 4 small SPMI mappings permanently (36 KiB total) via ml_io_map and NEVER call ml_io_unmap.
// On this 4K-page XNU kernel, calling ml_io_unmap on SPMI ranges can deadlock kernel_map at early boot
// or during sysctl writes.
extern vm_offset_t ml_io_map(vm_offset_t phys_addr, vm_size_t size);
static volatile uint32_t *map_perm(uint64_t phys, uint64_t size) {
  return (volatile uint32_t *)ml_io_map((vm_offset_t)phys, (vm_size_t)size);
}

static LCK_GRP_DECLARE(g_br_grp, "uke-boot-reset");
static LCK_MTX_DECLARE(g_br_lock, &g_br_grp);

struct reset_maps {
  int init_done;
  int open_rc;
  struct br_arbiter a;
  struct br_found f;
  volatile uint32_t *obs_ch;
  volatile uint32_t *chn_ch;
  int find;   // br_find's result, -1 before it ran
};
static struct reset_maps g_maps;

static int ensure_maps_locked(int want_write) {
  if (!g_maps.init_done) {
    memset(&g_maps, 0, sizeof g_maps);
    g_maps.find = -1;
    g_maps.a.ee = 0;   // qcom,ee = <0>
    g_maps.a.core = map_perm(SpmiCore, SpmiCoreSize);
    g_maps.a.cnfg = map_perm(SpmiCnfg, SpmiCnfgSize);
    if (!g_maps.a.core || !g_maps.a.cnfg) {
      g_maps.open_rc = 1;
      return 1;
    }
    g_maps.find = br_find(&g_maps.a, &g_maps.f);
    if (g_maps.find) {
      g_maps.open_rc = 2;
      g_maps.init_done = 1;
      return 2;
    }
    const uint64_t obs_off = (uint64_t)BR_OBS_EE_STRIDE * g_maps.a.ee +
                             (uint64_t)BR_OBS_APID_STRIDE * (uint32_t)g_maps.f.apid;
    volatile uint32_t *obs_page = map_perm(SpmiObsrvr + (obs_off & ~0xfffull), 0x1000);
    if (!obs_page) {
      g_maps.open_rc = 3;
      return 3;
    }
    g_maps.obs_ch = obs_page + ((obs_off & 0xfffull) / 4);
    g_maps.open_rc = 0;
    g_maps.init_done = 1;
  }
  if (g_maps.open_rc) return g_maps.open_rc;
  if (want_write && !g_maps.chn_ch) {
    const uint64_t chn_off = (uint64_t)BR_CHNL_APID_STRIDE * (uint32_t)g_maps.f.apid;
    volatile uint32_t *chn_page = map_perm(SpmiChnls + chn_off, 0x1000);
    if (!chn_page) return 4;
    g_maps.chn_ch = chn_page;
  }
  return 0;
}

static int read_cell_locked(uint8_t byte_addr, uint8_t *value) {
  g_maps.obs_ch[BR_CMD / 4] = br_cmd(BR_OP_EXT_READL, byte_addr, 0);
  int rc = br_wait(g_maps.obs_ch);
  if (rc) return rc;
  *value = (uint8_t)g_maps.obs_ch[BR_RDATA0 / 4];
  return 0;
}

static int write_cell_locked(uint8_t byte_addr, uint8_t value) {
  g_maps.chn_ch[BR_WDATA0 / 4] = value;
  g_maps.chn_ch[BR_CMD / 4] = br_cmd(BR_OP_EXT_WRITEL, byte_addr, 0);
  return br_wait(g_maps.chn_ch);
}

static int update_reboot_cell_locked(uint8_t mask_val, uint8_t *before, uint8_t *after) {
  int rc = read_cell_locked(BR_REBOOT_CELL, before);
  if (rc) return 10 + rc;
  uint8_t next = (uint8_t)((*before & ~BR_REBOOT_MASK) | (mask_val & BR_REBOOT_MASK));
  rc = write_cell_locked(BR_REBOOT_CELL, next);
  if (rc) return 20 + rc;
  rc = read_cell_locked(BR_REBOOT_CELL, after);
  if (rc) return 30 + rc;
  return *after == next ? 0 : 40;
}

// The arbiter and the SDAM cell, read only. Fills text; returns 0 when the cell can be written (version known, APID found, owned by this EE).
int boot_reset_probe(char *text, unsigned cap) {
  const uint64_t ver = psci(PsciVersion, 0);
  const int64_t f_reset = (int64_t)psci(PsciFeatures, PsciSystemReset), f2_32 = (int64_t)psci(PsciFeatures, PsciSystemReset2_32),
                f2_64 = (int64_t)psci(PsciFeatures, PsciSystemReset2_64);
  uint8_t cell = 0xff;
  lck_mtx_lock(&g_br_lock);
  int open_rc = ensure_maps_locked(0), read_rc = -1;
  if (!open_rc) read_rc = read_cell_locked(BR_REBOOT_CELL, &cell);
  const int writable = !open_rc && !read_rc && g_maps.f.owner == g_maps.a.ee;
  snprintf(text, cap, "psci v%x reset=%lld reset2_32=%lld reset2_64=%lld | spmi v%08x apids=%u open=%d find=%d apid=%d owner=%d sdam48=%02x read=%d ok=%d",
           (unsigned)ver, (long long)f_reset, (long long)f2_32, (long long)f2_64, g_maps.a.core ? g_maps.f.version : 0,
           g_maps.a.core ? g_maps.f.apids : 0, open_rc, g_maps.find, g_maps.find ? -1 : g_maps.f.apid,
           g_maps.find ? -1 : g_maps.f.owner, cell, read_rc, writable);
  lck_mtx_unlock(&g_br_lock);
  return writable ? 0 : 1;
}

// Writes "bootloader" into the reboot-reason cell and verifies it, without restarting. Done once early at boot, it sends every
// later panic/watchdog reset to fastboot instead of boot-looping.
int boot_reset_mark_bootloader(char *text, unsigned cap) {
  uint8_t before = 0xff, after = 0xff;
  lck_mtx_lock(&g_br_lock);
  int rc = ensure_maps_locked(1);
  if (rc) {snprintf(text, cap, "mark refused: open=%d find=%d", rc, g_maps.find); lck_mtx_unlock(&g_br_lock); return rc;}
  if (g_maps.f.owner != g_maps.a.ee) {snprintf(text, cap, "mark refused: apid %d is owned by EE %d", g_maps.f.apid, g_maps.f.owner); lck_mtx_unlock(&g_br_lock); return 5;}
  rc = update_reboot_cell_locked((uint8_t)(BR_REBOOT_BOOTLOADER << BR_REBOOT_SHIFT), &before, &after);
  snprintf(text, cap, "mark: cell %02x -> %02x rc=%d", before, after, rc);
  lck_mtx_unlock(&g_br_lock);
  return rc ? 10 + rc : 0;
}

// Clears the reboot-reason cell back to normal boot once userspace confirms a healthy boot.
int boot_reset_clear_bootloader(char *text, unsigned cap) {
  uint8_t before = 0xff, after = 0xff;
  lck_mtx_lock(&g_br_lock);
  int rc = ensure_maps_locked(1);
  if (rc) {snprintf(text, cap, "clear refused: open=%d find=%d", rc, g_maps.find); lck_mtx_unlock(&g_br_lock); return rc;}
  if (g_maps.f.owner != g_maps.a.ee) {snprintf(text, cap, "clear refused: apid %d is owned by EE %d", g_maps.f.apid, g_maps.f.owner); lck_mtx_unlock(&g_br_lock); return 5;}
  rc = update_reboot_cell_locked(0, &before, &after);
  snprintf(text, cap, "clear: cell %02x -> %02x rc=%d", before, after, rc);
  lck_mtx_unlock(&g_br_lock);
  return rc ? 10 + rc : 0;
}
