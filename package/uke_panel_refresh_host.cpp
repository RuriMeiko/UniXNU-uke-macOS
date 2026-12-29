// SPDX-License-Identifier: BSD-2-Clause-Patent
// Host test of UkePanelRefresh.h against a small model of the link, the panel and the display clock.
#include "UkePanelRefresh.h"
#include <cassert>
#include <cstdio>
#include <map>
#include <vector>
using namespace uke_panel;
struct Model {
    std::map<uint32_t, uint32_t> mdp, dsi[2]; std::vector<uint32_t> fifo[2]; std::vector<std::pair<int, int>> panel; uint32_t line = 300; bool dead = false, off = false; int writes = 0;
} m;
static uint32_t rdM(void *, uint32_t o) { if (o == kIntf[0] + kLineCount) return m.line = (m.line + 97) % kLines; return m.mdp[o]; }
static void wrM(void *, uint32_t o, uint32_t v) { ++m.writes; m.mdp[o] = v; }
static uint32_t rdD(void *, unsigned i, uint32_t o) { return m.dsi[i][o]; }
static void wrD(void *, unsigned i, uint32_t o, uint32_t v) {
    if (o == kIntCtrl) { m.dsi[i][o] = (v & 0xaaaaaaaau) | (m.dsi[i][o] & 0x55555555u & ~v); return; }
    if (o == kTpgData) m.fifo[i].push_back(v);
    if (o == kTpgReset && v) m.fifo[i].clear();
    if (o == kDmaTrigger && i == 0 && !m.dead) {
        assert(m.fifo[0] == m.fifo[1] && m.fifo[0].size() == 2 && m.fifo[0][0] == 0xc0390002u);
        assert((m.dsi[0][kDmaCtrl] >> 28) == 0xdu && (m.dsi[1][kDmaCtrl] >> 28) == 0x9u && m.dsi[1][kDmaTrigger] == 1u);
        assert((m.dsi[0][kTrigCtrl] & 0x1000fu) == 4u && m.dsi[0][kDmaSchedule] == (1u << 28 | 2285u));
        m.panel.push_back({int(m.fifo[0][1] & 0xff), int(m.fifo[0][1] >> 8 & 0xff)}); m.dsi[0][kIntCtrl] |= 1u;
    }
    m.dsi[i][o] = v;
}
static void nop(void *) {} static void wait(unsigned) {} static bool lk() { return true; } static void ul(bool) {}
static const Io io{nullptr, rdM, wrM, rdD, wrD, nop, wait, wait, lk, ul};
static void boot(uint32_t line) {
    m = Model{};
    for (unsigned i = 0; i < 2; ++i) {
        auto s = [&](uint32_t o, uint32_t v) { m.mdp[kIntf[i] + o] = v; };
        s(0, 1); s(8, line << 16 | 16); s(0xc, 2310 * line); s(0x14, 2 * line); s(0x1c, 148 * line); s(0x24, 2284 * line - 1); s(0x2c, 0); s(0x34, 0);
        s(0x34, 2284 * line - 1); s(0x2c, 148 * line); s(0x170, 2309 * line + 1); s(0x3c, 0x1ca0020u);
        m.dsi[i][kDsiTotal] = 2309u << 16 | (line - 1); m.dsi[i][kDsiCtrl] = 0x1f3; m.dsi[i][kDmaCtrl] = 0x10000000u; m.dsi[i][kIntCtrl] = 0x02000002u;
    }
}
static std::map<uint32_t, uint32_t> cc;
static uint32_t rdC(void *, uint32_t o) { return cc[o]; }
static void wrC(void *, uint32_t o, uint32_t v) { if (o == kPllMode) v = (v & kPllLatch) ? v | kPllAck : v & ~kPllAck; cc[o] = v; }
int main() {
    boot(572); const auto start = m.mdp; const auto dsi0 = m.dsi[0];
    assert(change(io, 144) == kOk);
    assert((m.panel == std::vector<std::pair<int, int>>{{0xff, 0x10}, {0xfb, 1}, {0xb2, 0}, {0xb3, 0}}));
    assert(m.mdp[0x35008] == (477u << 16 | 16) && m.mdp[0x3600c] == 2310 * 477 && m.mdp[0x35024] == 2284 * 477 - 1 && m.mdp[0x35170] == 2309 * 477 + 1);
    assert(m.dsi[1][kDsiTotal] == (2309u << 16 | 476) && m.dsi[0][kTimingDb] == 0 && m.mdp[kCtl0 + kCtlIntfFlush] == 6);
    assert(m.dsi[0][kDsiCtrl] == 0x1f3 && m.dsi[0][kDmaCtrl] == 0x10000000u && m.dsi[0][kIntCtrl] == 0x02000002u);
    assert(change(io, 144) == kOk && m.panel.size() == 4);                       // already there: nothing sent
    m.panel.clear(); assert(change(io, 120) == kOk);
    assert((m.panel == std::vector<std::pair<int, int>>{{0xff, 0x10}, {0xfb, 1}, {0xb2, 0x91}, {0xb3, 0x40}}));
    for (auto &r : start) assert(m.mdp[r.first] == r.second);                    // there and back leaves the firmware's timing
    for (uint32_t o : {kDsiTotal, kDsiCtrl, kDmaCtrl}) assert(m.dsi[0][o] == dsi0.at(o));
    boot(572); for (uint32_t i : kIntf) m.mdp[i + 0x2c] = m.mdp[i + 0x34] = 0;      // this firmware: active region off, stays off
    assert(change(io, 144) == kOk && m.mdp[0x3502c] == 0 && m.mdp[0x36034] == 0 && m.mdp[0x3500c] == 2310 * 477);
    boot(600); m.writes = 0; assert(change(io, 144) == kUnknownTiming && !m.writes && m.panel.empty());
    boot(572); m.mdp[0x3601c] += 1; m.writes = 0; assert(change(io, 144) == kUnevenTiming && !m.writes);
    boot(572); m.mdp[0x36000] = 0; assert(change(io, 144) == kNotRunning);
    boot(572); m.dead = true; m.writes = 0; assert(change(io, 144) == kCommandLost && !m.writes);   // panel silent: link untouched
    const ClockIo ck{nullptr, rdC, wrC, wait};
    cc = {{kPllMode, kPllLocked | 7}, {kPllL, 0x44440050u}, {kPllAlpha, 0x5000}, {kMdpClockCfg, 0x105}};
    assert(clockKhz(ck) == 514000); assert(setClock(ck, 600000) && clockKhz(ck) == 600000 && cc[kPllL] == 0x4444005du && cc[kPllAlpha] == 0xc000);
    assert(!(cc[kPllMode] & kPllLatch)); assert(setClock(ck, 514000) && clockKhz(ck) == 514000);
    cc[kMdpClockCfg] = 0x103; assert(!setClock(ck, 600000));
    puts("panel refresh host test passed");
}
