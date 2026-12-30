// SPDX-License-Identifier: GPL-3.0-or-later
// Runs an image of fes's fast 680x0 tests (sim/fast68k in fes) on the A4000's processor card, and writes the memory that it leaves.
//   Vfast_card_sim_top IMAGE --program        a program at 07000000: prints what it writes to BFE000 to BFE007, and ends when it writes to BFE008
//   Vfast_card_sim_top IMAGE OUT [--cacr N] [--unit BYTES] [--seed N] [--irq] [--max CLOCKS] [--trace]
// The board is memory of 256 MiB with ports of 32, 16 or 8 bits. The image's page tables put every second page of UNIT bytes
// into the fast RAM at 07000000, which is SDRAM behind the second-level cache.
#include "Vfast_card_sim_top.h"
#include "Vfast_card_sim_top___024root.h"
#include "verilated.h"
#include <cstdint>
#include <cstdio>
#include <cstdlib>
#include <string>
#include <vector>
static uint64_t rnd = 88172645463325252ull;
static unsigned rn(unsigned n) { rnd ^= rnd << 13; rnd ^= rnd >> 7; rnd ^= rnd << 17; return unsigned(rnd >> 20) % n; }

int main(int argc, char** argv) {
    std::string in, out; unsigned cacr = 0x80008000, unit = 0; bool irq = false, trace = false, program = false; uint64_t max = 100000000, seed = 1;
    for (int i = 1; i < argc; i++) {
        std::string a = argv[i]; auto n = [&] { return strtoull(argv[++i], nullptr, 0); };
        if (a == "--cacr") cacr = n(); else if (a == "--unit") unit = n(); else if (a == "--seed") seed = n(); else if (a == "--irq") irq = true;
        else if (a == "--trace") trace = true; else if (a == "--program") program = true; else if (a == "--max") max = n(); else if (in.empty()) in = a; else out = a;
    }
    rnd ^= seed * 0x9E3779B97F4A7C15ull; for (int i = 0; i < 9; i++) rn(2);
    std::vector<uint8_t> mem(1 << 28); FILE* f = fopen(in.c_str(), "rb"); if (!f || !fread(mem.data(), 1, 1 << 24, f)) return 2; fclose(f);
    VerilatedContext ctx; ctx.randReset(2); ctx.randSeed(seed); Vfast_card_sim_top t{&ctx}; auto& r = *t.rootp;
    auto& chip = r.fast_card_sim_top__DOT__chip__BRA__1__KET____DOT__model__DOT__mem;
    // A byte of the fast RAM at 07000000: the chip's last quarter, and where the model keeps a halfword.
    auto cell = [&](uint32_t at) -> SData& { uint32_t h = (at + 0x3000000) >> 1; return chip[(h >> 10 & 3) << 23 | (h >> 12) << 10 | (h & 1023)]; };
    if (unit || program) for (uint32_t i = 0; i < 1 << 24; i += 2) cell(i) = mem[i] << 8 | mem[i + 1];
    if (program) { mem.assign(mem.size(), 0); mem[0] = mem[4] = 7; mem[1] = 0xF0; }
    t.rst = 1; t.reset_n = 1; t.clk = t.clk3 = t.fast_clk = 0; t.dsack_n = 3; t.berr_n = 1; t.ipl_n = 7; t.cpu_req = 0; t.ram_req = 0;
    uint32_t before[2] = {}; int wait = 0, result = -1; uint64_t cycles = 0, n = 0; bool active = false;
    for (;; n++) {
        if (n == max) { printf("stuck after %llu bus cycles, at %06x\n", (unsigned long long)cycles, t.addr); if (out.empty()) return 1; break; }
        if (n == 64) { t.rst = 0; for (int i = 0; i < 2; i++) before[i] = t.violations[i]; }
        for (int i = 1; i < 12; i++) { t.fast_clk = !(i & 1); if (i == 2 || i == 6 || i == 10) t.clk3 = 0; if (i == 4 || i == 8) t.clk3 = 1; if (i == 6) t.clk = 0; t.eval(); }
        // The board: what the registers show before the edge, and what they show after it.
        const bool as = !t.as_n, rw = t.rw; const uint32_t at = t.addr | (t.beyond ? 0x0F000000 : 0), dout = t.dout; const int siz = t.siz ? t.siz : 4;
        int dsack = 3; bool berr = false; uint32_t din = rnd;
        if (!as) { active = false; wait = rn(4) ? rn(3) : rn(40); }
        else if (wait) wait--;
        else {
            const int port = at >= 0xFFF000 && at < 0x1000000 ? 4 : (at >> 14) % 7 == 3 ? 2 : (at >> 14) % 7 == 5 ? 1 : 4, off = at & (port - 1), moved = siz < port - off ? siz : port - off;
            dsack = port == 4 ? 0 : port == 2 ? 1 : 2;
            if (at >> 12 == 0xE00) { berr = true; dsack = 3; }
            for (int i = 0; i < port; i++) { const int shift = 24 - 8 * i; din = (din & ~(255u << shift)) | uint32_t(mem[(at & -port) + i]) << shift; }
            if (at == 0xFFFFD0) din = cacr;
            if (!active && !rw && !berr) {
                for (int i = 0; i < moved; i++) mem[at + i] = dout >> (24 - 8 * (off + i));
                if (at <= 0xFFFFF1 && at + moved > 0xFFFFF1 && result < 0) { result = mem[0xFFFFF0] << 8 | mem[0xFFFFF1]; if (out.empty()) break; }
                if (at <= 0xFFFFF9 && at + moved > 0xFFFFF9) break;
            }
            if (!active) cycles++;
            if (!active && !rw && program && at >> 4 == 0xBFE00) {
                if ((at & 15) == 8) { printf("the end after %llu clocks\n", (unsigned long long)n); return 0; }
                printf("%s %08x at %llu\n", at & 4 ? "sum " : "mark", dout, (unsigned long long)n);
            }
            if (!active && trace) printf("%llu %s %07x siz %d %08x%s\n", (unsigned long long)n, rw ? "R" : "W", at, siz, rw ? din : dout, berr ? " bus error" : "");
            if (!active && !rw && at >= 0xFFFFE4 && at < 0xFFFFF0) printf("%s %08x\n", at >= 0xFFFFEC ? "unexpected exception, pc" : at >= 0xFFFFE8 ? "format and vector, or status" : "address", dout);
            active = true;
        }
        t.clk = t.clk3 = t.fast_clk = 1; t.eval();
        t.phase = (t.phase + 1) & 7; t.phase0 = t.phase & 1; t.dsack_n = dsack; t.berr_n = !berr; t.din = din;
        // Traffic on the first chip changes from quiet to all slots.
        const unsigned load = program ? 0 : n >> 12 & 3; t.ram_req = t.phase == 1 && rn(4) < load; if (t.phase == 1) { t.ram_we = rn(2); t.ram_be = rn(256); }
        if (t.phase == 4) t.cpu_req = rn(8) < load;
        if (result >= 0) t.ipl_n = 0; else if (irq) { if (t.ipl_n == 7 && !rn(1500)) t.ipl_n = 6 - rn(6); else if (t.ipl_n != 7 && !rn(100)) t.ipl_n = 7; }
        if (t.halted) { puts("the processor has halted"); return 1; }
        if (t.both) { puts("two drive the SDRAM's data lines"); return 1; }
    }
    if (t.violations[0] != before[0] || t.violations[1] != before[1]) { puts("the SDRAM chips' rules were broken"); return 1; }
    printf("result %d after %llu clocks and %llu bus cycles\n", result, (unsigned long long)n, (unsigned long long)cycles);
    if (!out.empty()) {
        // What the second-level cache still has, and then the pages from where they were.
        for (unsigned i = 0; i < 4096; i++) {
            const unsigned tag = r.fast_card_sim_top__DOT__card__DOT__tags__DOT__mem[i];
            if ((tag & 0xC00) != 0xC00) continue;
            const uint32_t line = (tag & 0x1FF) << 17 | i << 5;
            if (line >> 24 != 3) { puts("a dirty line from nowhere"); return 1; }
            for (unsigned b = 0; b < 32; b += 2) {
                auto byte = [&](unsigned k) -> unsigned {
                    const unsigned at = i << 2 | k >> 3;
                    switch (k & 7) {
                    case 0: return r.fast_card_sim_top__DOT__card__DOT__lane__BRA__7__KET____DOT__data__DOT__mem[at];
                    case 1: return r.fast_card_sim_top__DOT__card__DOT__lane__BRA__6__KET____DOT__data__DOT__mem[at];
                    case 2: return r.fast_card_sim_top__DOT__card__DOT__lane__BRA__5__KET____DOT__data__DOT__mem[at];
                    case 3: return r.fast_card_sim_top__DOT__card__DOT__lane__BRA__4__KET____DOT__data__DOT__mem[at];
                    case 4: return r.fast_card_sim_top__DOT__card__DOT__lane__BRA__3__KET____DOT__data__DOT__mem[at];
                    case 5: return r.fast_card_sim_top__DOT__card__DOT__lane__BRA__2__KET____DOT__data__DOT__mem[at];
                    case 6: return r.fast_card_sim_top__DOT__card__DOT__lane__BRA__1__KET____DOT__data__DOT__mem[at];
                    default: return r.fast_card_sim_top__DOT__card__DOT__lane__BRA__0__KET____DOT__data__DOT__mem[at];
                    }
                };
                cell((line & 0xFFFFFF) + b) = byte(b) << 8 | byte(b + 1);
            }
        }
        if (unit) for (uint32_t p = unit; p < 1 << 24; p += 2 * unit) if (p >= 0x8000 && p < 0xC00000) for (uint32_t i = p; i < p + unit; i += 2) { mem[i] = cell(i) >> 8; mem[i + 1] = cell(i); }
        FILE* o = fopen(out.c_str(), "wb"); if (!o || fwrite(mem.data(), 1, 1 << 24, o) != 1 << 24 || fclose(o)) return 2;
    }
    return result != 1;
}
