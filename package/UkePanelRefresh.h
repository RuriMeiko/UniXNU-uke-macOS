// SPDX-License-Identifier: BSD-2-Clause-Patent
// 120 <-> 144 Hz on the uke panel (o82, dual DSI, DSC, video mode), without a new link clock.
//
// The vendor's two timings differ in one number: the horizontal front porch, 113 or 18 pixels, so a line is 572 or 477 pixel
// clocks and 2310 lines take 1/120 or 1/144 s. The panel is told with four short writes first (ff 10, fb 01, b2, b3).
// Sequence and register meaning: MiCode/vendor_opensource_display-drivers, branch uke-v-oss (dsi_ctrl_hw_cmn.c, sde_hw_intf.c).
//
// Nothing is computed from a table of absolute values: the running timing is read, must be exactly one of the two known ones on
// both links, and only what depends on the line length is scaled. Anything unexpected is refused before the first write.
#pragma once
#include <stdint.h>

namespace uke_panel {
constexpr uint32_t kIntf[2] = {0x35000u, 0x36000u};          // INTF1 = DSI0, INTF2 = DSI1
constexpr uint32_t kLines = 2310u, kLine120 = 572u, kLine144 = 477u;
constexpr uint32_t kIntfEn = 0x000u, kHsyncCtl = 0x008u, kFrameCount = 0x0acu, kLineCount = 0x0b0u, kUnderrun = 0x268u;
constexpr uint32_t kFetchStart = 0x170u, kIntfConfig = 0x004u;
// Registers that hold lines * line length (+ 0, + 0, + 0, - 1, + 0, - 1, + 1).
struct Scaled { uint32_t offset; int32_t bias; };
constexpr Scaled kScaled[] = {{0x00cu, 0}, {0x014u, 0}, {0x01cu, 0}, {0x024u, -1}, {0x02cu, 0}, {0x034u, -1}, {kFetchStart, 1}};
constexpr unsigned kScaledCount = sizeof(kScaled) / sizeof(kScaled[0]);
constexpr uint32_t kDsiCtrl = 0x004u, kDsiTotal = 0x02cu, kDmaCtrl = 0x03cu, kDmaLength = 0x04cu, kTrigCtrl = 0x084u;
constexpr uint32_t kDmaTrigger = 0x090u, kDmaSchedule = 0x100u, kIntCtrl = 0x110u, kTpgCtrl = 0x15cu, kTpgData = 0x17cu;
constexpr uint32_t kTimingFlush = 0x1e4u, kTimingDb = 0x1e8u, kTpgReset = 0x1ecu;
constexpr uint32_t kCtl0 = 0x15000u, kCtlFlush = 0x018u, kCtlIntfFlush = 0x110u;
constexpr uint32_t kScheduleLine = 2136u + 146u + 2u + 1u;   // first line of the vertical front porch, as the vendor does

enum Error { kOk = 0, kNotRunning = 1, kUnknownTiming = 2, kUnevenTiming = 3, kCommandLost = 4, kNotLatched = 5, kBusy = 6 };

struct Io {
    void *cookie;
    uint32_t (*mdp)(void *, uint32_t);
    void (*setMdp)(void *, uint32_t, uint32_t);
    uint32_t (*dsi)(void *, unsigned, uint32_t);
    void (*setDsi)(void *, unsigned, uint32_t, uint32_t);
    void (*barrier)(void *);
    void (*sleepMs)(unsigned);
    void (*delayUs)(unsigned);
    bool (*lock)(void);          // interrupts off
    void (*unlock)(bool);
};

struct Timing { uint32_t line; uint32_t scaled[2][kScaledCount]; uint32_t hsync[2]; uint32_t total[2]; };

inline Error read(const Io &io, Timing &t) {
    t.line = 0u;
    for (unsigned i = 0; i < 2u; ++i) {
        if (!(io.mdp(io.cookie, kIntf[i] + kIntfEn) & 1u)) return kNotRunning;
        t.hsync[i] = io.mdp(io.cookie, kIntf[i] + kHsyncCtl);
        t.total[i] = io.dsi(io.cookie, i, kDsiTotal);
        const uint32_t line = t.hsync[i] >> 16;
        if (line != kLine120 && line != kLine144) return kUnknownTiming;
        if (i && line != t.line) return kUnevenTiming;
        t.line = line;
        if (t.total[i] != (((kLines - 1u) << 16) | (line - 1u))) return kUnknownTiming;
        for (unsigned r = 0; r < kScaledCount; ++r) {
            const uint32_t value = io.mdp(io.cookie, kIntf[i] + kScaled[r].offset);
            t.scaled[i][r] = value;
            // Off: programmable fetch, or the active region (INTF_CONFIG bit 30), which this firmware leaves unused.
            if (!value && (kScaled[r].offset == kFetchStart || kScaled[r].offset == 0x02cu || kScaled[r].offset == 0x034u)) continue;
            if ((value - uint32_t(kScaled[r].bias)) % line) return kUnevenTiming;
        }
        if (t.scaled[i][0] != kLines * line) return kUnknownTiming;
    }
    return kOk;
}

inline uint32_t rescale(uint32_t value, int32_t bias, uint32_t from, uint32_t to) {
    return value ? (value - uint32_t(bias)) / from * to + uint32_t(bias) : 0u;
}

// One DCS write of a register and a value to both halves of the panel at once, from the controllers' own FIFO (no memory, no SMMU).
// DSI0 is the broadcast master: DSI1 is armed first and leaves with it, in the next vertical front porch.
inline bool write(const Io &io, uint8_t reg, uint8_t value) {
    void *c = io.cookie;
    const uint32_t packet[2] = {0xc0390002u, 0xffff0000u | uint32_t(value) << 8 | reg};   // long write, 2 bytes, last
    uint32_t ctrl[2], dma[2], trig[2], schedule[2];
    for (unsigned n = 0; n < 2u; ++n) {
        ctrl[n] = io.dsi(c, n, kDsiCtrl); dma[n] = io.dsi(c, n, kDmaCtrl);
        trig[n] = io.dsi(c, n, kTrigCtrl); schedule[n] = io.dsi(c, n, kDmaSchedule);
        io.setDsi(c, n, kDsiCtrl, ctrl[n] | 1u << 2);                                     // command engine on beside video
        io.setDsi(c, n, kTrigCtrl, (trig[n] & ~(1u << 16 | 0xfu)) | 4u);                 // software trigger
        const uint32_t irq = io.dsi(c, n, kIntCtrl) & 0xaaaaaaaau;                       // enables only: writing a status bit clears it
        io.setDsi(c, n, kIntCtrl, irq | 1u);
        io.setDsi(c, n, kDmaSchedule, 1u << 28 | kScheduleLine);
        io.setDsi(c, n, kTpgCtrl, 3u << 16 | 1u << 2 | 1u << 1);
        io.setDsi(c, n, kTpgData, packet[0]);
        io.setDsi(c, n, kTpgData, packet[1]);
        io.setDsi(c, n, kDmaCtrl, (dma[n] & ~(1u << 26 | 1u << 30)) | 1u << 31 | 1u << 28 | (n ? 0u : 1u << 30));
        io.setDsi(c, n, kDmaLength, sizeof(packet));
    }
    io.barrier(c);
    bool sent = false;
    for (unsigned tries = 0; tries < 20u && !sent; ++tries) {
        const bool irq = io.lock();
        const uint32_t line = io.mdp(c, kIntf[0] + kLineCount);
        if (line + 40u < kScheduleLine || line > kScheduleLine + 1u) {
            io.setDsi(c, 1u, kDmaTrigger, 1u);
            io.setDsi(c, 0u, kDmaTrigger, 1u);
            io.barrier(c);
            sent = true;
        }
        io.unlock(irq);
        if (!sent) io.delayUs(500u);
    }
    bool done = false;
    for (unsigned ms = 0; sent && ms < 40u && !done; ++ms) {
        io.sleepMs(1u);
        done = io.dsi(c, 0u, kIntCtrl) & 1u;
    }
    for (unsigned n = 0; n < 2u; ++n) {
        io.setDsi(c, n, kIntCtrl, (io.dsi(c, n, kIntCtrl) & 0xaaaaaaaau) | 1u);
        io.setDsi(c, n, kTpgCtrl, 0u);
        io.setDsi(c, n, kTpgReset, 1u);
        io.delayUs(1u);
        io.setDsi(c, n, kTpgReset, 0u);
        io.setDsi(c, n, kDmaSchedule, schedule[n]);
        io.setDsi(c, n, kDmaCtrl, dma[n]);
        io.setDsi(c, n, kTrigCtrl, trig[n]);
        io.setDsi(c, n, kDsiCtrl, ctrl[n]);
    }
    io.barrier(c);
    return done;
}

inline bool tellPanel(const Io &io, uint32_t hz) {
    const uint8_t writes[4][2] = {{0xff, 0x10}, {0xfb, 0x01}, {0xb2, uint8_t(hz == 144u ? 0x00 : 0x91)},
                                  {0xb3, uint8_t(hz == 144u ? 0x00 : 0x40)}};
    for (const auto &w : writes) if (!write(io, w[0], w[1])) return false;
    return true;
}

inline void program(const Io &io, const Timing &t, uint32_t line) {
    void *c = io.cookie;
    for (unsigned i = 0; i < 2u; ++i) {
        io.setDsi(c, i, kTimingDb, 1u);                       // take the new total together with the DPU's flush
        io.setDsi(c, i, kDsiTotal, (kLines - 1u) << 16 | (line - 1u));
        io.setDsi(c, i, kTimingFlush, 1u);
        io.setMdp(c, kIntf[i] + kHsyncCtl, line << 16 | (t.hsync[i] & 0xffffu));
        for (unsigned r = 0; r < kScaledCount; ++r)
            io.setMdp(c, kIntf[i] + kScaled[r].offset, rescale(t.scaled[i][r], kScaled[r].bias, t.line, line));
    }
    io.barrier(c);
    io.setMdp(c, kCtl0 + kCtlIntfFlush, 1u << 1 | 1u << 2);
    io.setMdp(c, kCtl0 + kCtlFlush, 1u << 31);
    io.barrier(c);
}

inline Error change(const Io &io, uint32_t hz) {
    Timing t{};
    if (const Error e = read(io, t)) return e;
    const uint32_t line = hz == 144u ? kLine144 : kLine120;
    if (line == t.line) return kOk;
    // Slowing down, the panel is told after the link; speeding up, before it: it never gets lines faster than it expects.
    if (hz == 144u && !tellPanel(io, hz)) { (void)tellPanel(io, 120u); return kCommandLost; }
    bool programmed = false;
    for (unsigned tries = 0; tries < 20u && !programmed; ++tries) {
        const bool irq = io.lock();
        const uint32_t now = io.mdp(io.cookie, kIntf[0] + kLineCount);
        if (now > 200u && now < 1600u) { program(io, t, line); programmed = true; }       // well inside one frame
        io.unlock(irq);
        if (!programmed) io.delayUs(700u);
    }
    if (!programmed) { if (hz == 144u) (void)tellPanel(io, 120u); return kBusy; }
    io.sleepMs(30u);
    for (unsigned i = 0; i < 2u; ++i) io.setDsi(io.cookie, i, kTimingDb, 0u);
    io.barrier(io.cookie);
    if (hz != 144u && !tellPanel(io, hz)) return kCommandLost;
    Timing after{};
    if (const Error e = read(io, after)) return e;
    return after.line == line ? kOk : kNotLatched;
}

// The DPU's own clock: PLL0 / 3. Two mixers draw 1600 pixels each per line, so 144 Hz needs 1600 * 2310 * 144 * 1.05 = 559 MHz,
// more than the 514 the firmware leaves; the next step the vendor uses is 600, in the same voltage range (VDD_HIGH) as 514.
// Changed live by latching new multipliers, as alpha_pll_lucid_evo_set_rate does.
constexpr uint32_t kPllMode = 0x00u, kPllL = 0x10u, kPllAlpha = 0x14u, kMdpClockCfg = 0x80dcu;
constexpr uint32_t kPllReset = 1u << 2, kPllLatch = 1u << 14, kPllAck = 1u << 13, kPllLocked = 1u << 31;
struct ClockIo { void *cookie; uint32_t (*rd)(void *, uint32_t); void (*wr)(void *, uint32_t, uint32_t); void (*delayUs)(unsigned); };

inline uint32_t clockKhz(const ClockIo &io) {
    const uint32_t cfg = io.rd(io.cookie, kMdpClockCfg), div = (cfg & 0x1fu) + 1u;       // in halves
    if (((cfg >> 8) & 7u) != 1u) return 0u;                                              // not from PLL0
    const uint64_t mult = uint64_t(io.rd(io.cookie, kPllL) & 0xffffu) << 16 | (io.rd(io.cookie, kPllAlpha) & 0xffffu);
    return uint32_t((mult * 19200u >> 16) * 2u / div);
}
inline bool setClock(const ClockIo &io, uint32_t khz) {
    if ((io.rd(io.cookie, kMdpClockCfg) & 0x71fu) != 0x105u) return false;               // PLL0 / 3 only
    const uint32_t mode = io.rd(io.cookie, kPllMode);
    if (!(mode & kPllReset) || !(mode & kPllLocked)) return false;
    const uint64_t mult = ((uint64_t(khz) * 3u << 16) + 19199u) / 19200u;
    io.wr(io.cookie, kPllL, (io.rd(io.cookie, kPllL) & 0xffff0000u) | uint32_t(mult >> 16));
    io.wr(io.cookie, kPllAlpha, uint32_t(mult & 0xffffu));
    io.wr(io.cookie, kPllMode, mode | kPllLatch);
    io.delayUs(2u);
    const bool taken = io.rd(io.cookie, kPllMode) & kPllAck;
    io.wr(io.cookie, kPllMode, mode & ~kPllLatch);
    for (unsigned us = 0; us < 200u; us += 10u) {
        io.delayUs(10u);
        if (io.rd(io.cookie, kPllMode) & kPllLocked) return taken;
    }
    return false;
}
}  // namespace uke_panel
