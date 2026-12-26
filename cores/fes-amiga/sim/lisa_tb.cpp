// SPDX-License-Identifier: GPL-3.0-or-later
// Tests Lisa on its own, one random line after the other.
//
//   Vlisa_sim_top aga|denise [--lines N] [--seed S]
//
// aga     every line has a random mode, scroll, window, sprites and palette. A
//         model works out each pixel from the register descriptions, without a
//         pipeline, and rgb and CLXDAT have to match it.
// denise  only what Denise has as well. Lisa has to give the same picture in the
//         same clocks, also when colours change within the line.
#include "Vlisa_sim_top.h"
#include "verilated.h"
#include <cstdint>
#include <cstdio>
#include <cstdlib>
#include <cstring>
#include <map>
#include <string>
#include <vector>

static const int SLOTS = 227, FIRST = 20, LATENCY = 9;      // pixels before slot FIRST are not compared
enum { CLXDAT = 0x00E, STRHOR = 0x03C, DIWSTRT = 0x08E, DIWSTOP = 0x090, CLXCON = 0x098, CON0 = 0x100, CON1 = 0x102, CON2 = 0x104,
       CON3 = 0x106, CON4 = 0x10C, CLXCON2 = 0x10E, BPL1DAT = 0x110, SPR0POS = 0x140, COLOR = 0x180, DIWHIGH = 0x1E4, FMODE = 0x1FC };
static uint64_t seed = 1;
static uint32_t rnd(uint32_t n) { seed ^= seed << 13; seed ^= seed >> 7; seed ^= seed << 17; return uint32_t(seed >> 32) % n; }
static uint64_t rnd64() { return uint64_t(rnd(0xFFFFFFFF)) << 32 ^ rnd(0xFFFFFFFF); }

struct Write { int reg; uint16_t v; bool dma = false; uint64_t wide = 0; };
static Vlisa_sim_top d;
static uint32_t shown[SLOTS * 8 + 64], shown_denise[SLOTS * 8 + 64];
static uint16_t clx, clx_denise;

static void clock_slot(const Write* w, int slot, bool read_clx = false, int read_reg = 0) {
    for (int p = 0; p < 8; p++) {
        d.phase = p; d.rga = (w ? w->reg : read_clx ? CLXDAT : read_reg ? read_reg : 0x1FE) >> 1; d.rga_we = w != nullptr;
        d.rga_dma = w && w->dma; d.cdb = w ? w->v : 0; d.fetch = w ? w->wide : 0; d.clx_read = read_clx;
        d.clk = 0; d.eval();
        if (p == 7) { clx = d.dout; clx_denise = d.denise_dout; }
        if (slot >= 0) { shown[slot * 8 + p] = d.rgb; shown_denise[slot * 8 + p] = d.denise_rgb; }
        d.clk = 1; d.eval();
    }
}

// The palette as the registers describe it.
static uint32_t pal[256];
static uint32_t spread(uint16_t v) { return (v & 0xF00) << 8 | (v & 0xF0) << 4 | (v & 0xF); }
static void poke_color(int i, uint16_t v, bool loct) {
    pal[i] = loct ? (pal[i] & 0xF0F0F0) | spread(v) : spread(v) * 17;
}

struct Sprite { int pos; uint64_t a, b; bool armed, attach; };
struct Line {
    int con0, con1, con2, con3, con4, fmode, clxcon, clxcon2, start, stop;      // window in 35 ns
    Sprite spr[8];
    struct Fetch { int slot; uint64_t plane[8]; };
    std::vector<Fetch> fetches;
    int bpu() const { return con0 & 16 ? 8 : con0 >> 12 & 7; }
    int pixel() const { return con0 & 0x40 ? 1 : con0 & 0x8000 ? 2 : 4; }          // clocks per pixel
    int width() const { return (fmode & 3) == 0 ? 16 : (fmode & 3) == 3 ? 64 : 32; }
};

static int fail(const char* what, int n, const Line& l, int x, uint32_t got, uint32_t want) {
    printf("%s: line %d, pixel %d: %06x, not %06x\n con0 %04x con1 %04x con2 %04x con3 %04x con4 %04x fmode %04x window %d to %d\n",
           what, n, x, got, want, l.con0, l.con1, l.con2, l.con3, l.con4, l.fmode, l.start, l.stop);
    return 1;
}

int main(int argc, char** argv) {
    bool same = false; int lines = 2000;
    for (int i = 1; i < argc; i++) {
        std::string a = argv[i];
        if (a == "denise") same = true;
        else if (a == "aga") same = false;
        else if (a == "--lines") lines = atoi(argv[++i]);
        else if (a == "--seed") seed = strtoull(argv[++i], nullptr, 0) * 0x9E3779B97F4A7C15ull + 1;
        else { printf("unknown argument %s\n", a.c_str()); return 2; }
    }
    d.rst = 1; for (int i = 0; i < 4; i++) clock_slot(nullptr, -1);
    d.rst = 0;
    auto put = [&](int reg, uint16_t v) { Write w{reg, v}; clock_slot(&w, -1); };
    for (int bank = 0; bank < (same ? 1 : 8); bank++)
        for (int loct = 0; loct < (same ? 1 : 2); loct++) {
            if (!same) put(CON3, bank << 13 | 0x0C00 | loct << 9);
            for (int i = 0; i < 32; i++) { uint16_t v = rnd(4096); put(COLOR + 2 * i, v); poke_color(bank * 32 + i, v, loct); }
        }
    long pixels = 0; std::map<std::string, int> seen;
    for (int n = 0; n < lines; n++) {
        Line l{};
        // A line's settings. ----------------------------------------------------
        int res = rnd(same ? 2 : 3), kind = rnd(5);
        int bpu = same ? rnd(res ? 5 : 7) : rnd(9);
        bool ham = false, dpf = false;
        if (kind == 0) dpf = true;
        if (kind == 1 && !(same && res)) { ham = true; bpu = same || rnd(2) ? 6 : 8; }
        if (kind == 2 && !same) bpu = 6;
        l.con0 = (bpu == 8 ? 0x10 : bpu << 12) | ham << 11 | dpf << 10 | (res == 1) << 15 | (res == 2) << 6 | (same ? 0 : rnd(4) != 0);
        l.con1 = same ? rnd(256) : rnd(65536);
        l.con2 = rnd(5) | rnd(5) << 3 | rnd(2) << 6 | (same ? 0 : (rnd(4) == 0) << 9);
        l.con3 = same ? 0 : rnd(8) << 13 | rnd(8) << 10 | rnd(4) << 6 | (rnd(3) == 0) << 5 | (rnd(3) == 0) << 1;
        l.con4 = same || rnd(3) == 0 ? 0x0011 : rnd(65536);
        l.fmode = same ? 0 : rnd(16);
        l.clxcon = rnd(65536); l.clxcon2 = same ? 0 : (rnd(4) | rnd(4) << 6);
        if (rnd(2)) l.clxcon &= 0xF03F;                         // so that something collides
        int hs = rnd(3) ? 100 + rnd(80) : 60 + rnd(300), he = std::max(300, hs + 20) + rnd(70);
        bool high = !same && rnd(2);
        l.start = hs * 4 + (high ? rnd(4) : 0); l.stop = he * 4 + (high ? rnd(4) : 0);
        if (!high) { l.start = std::max(l.start & 0x3FF, 12); l.stop = (l.stop & 0x3FF) | 0x400; }
        if (high) l.stop = std::min(l.stop, 1800);
        std::vector<Write> setup = {
            {CON0, uint16_t(l.con0)}, {CON1, uint16_t(l.con1)}, {CON2, uint16_t(l.con2)}, {CLXCON, uint16_t(l.clxcon)},
            {DIWSTRT, uint16_t(l.start >> 2 & 0xFF)}, {DIWSTOP, uint16_t(l.stop >> 2 & 0xFF)}};
        if (!same) for (Write w : {Write{CON3, uint16_t(l.con3)}, Write{CON4, uint16_t(l.con4)}, Write{CLXCON2, uint16_t(l.clxcon2)},
                                   Write{FMODE, uint16_t(l.fmode)}}) setup.push_back(w);
        if (high) setup.push_back({DIWHIGH, uint16_t((l.start >> 10 & 1) << 5 | (l.start & 3) << 3 | (l.stop >> 10 & 1) << 13 | (l.stop & 3) << 11)});
        int spr_mode = l.fmode >> 2 & 3, spr_width = spr_mode == 0 ? 16 : spr_mode == 3 ? 64 : 32;
        for (int i = 0; i < 8; i++) {
            Sprite& s = l.spr[i];
            s.pos = same ? (90 + rnd(330)) * 4 : rnd(6) ? 400 + rnd(500) : 400 + rnd(1300);
            s.a = rnd64(); s.b = rnd(2) ? rnd64() : 0; s.armed = rnd(4) != 0; s.attach = rnd(3) == 0;
            bool dma = !same && rnd(4);
            if (!dma) { s.a = (s.a >> 48) * 0x0001000100010001ull; s.b = (s.b >> 48) * 0x0001000100010001ull; }
            int r = SPR0POS + 8 * i;
            setup.push_back({r, uint16_t(s.pos >> 3 & 0xFF)});
            setup.push_back({r + 2, uint16_t((s.pos >> 2 & 1) | (s.pos & 3) << 3 | s.attach << 7)});
            setup.push_back({r + 6, uint16_t(s.b >> 48), dma, s.b});
            if (s.armed) setup.push_back({r + 4, uint16_t(s.a >> 48), dma, s.a});
        }
        // Fetches: BPL8DAT to BPL1DAT in eight slots. ----------------------------------
        std::map<int, Write> bus;
        int period = l.width() * l.pixel(), group = std::max(period / 8, 8);          // in clocks, in slots
        for (int slot = 24 + rnd(16); slot + 8 < 215; slot += group) {
            Line::Fetch f{slot + 7, {}};
            for (int p = 0; p < 8; p++) {
                f.plane[p] = rnd(8) ? rnd64() : 0;
                bool dma = l.fmode & 3 || rnd(2);
                if (!dma) f.plane[p] = (f.plane[p] >> 48) * 0x0001000100010001ull;
                bus[slot + 7 - p] = {BPL1DAT + 2 * p, uint16_t(f.plane[p] >> 48), dma, f.plane[p]};
            }
            l.fetches.push_back(f);
        }
        if (same) for (int i = rnd(20); i > 0; i--) { int s = 60 + rnd(150); if (!bus.count(s)) bus[s] = {COLOR + 2 * int(rnd(32)), uint16_t(rnd(4096))}; }

        for (auto& w : setup) clock_slot(&w, -1);
        Write strobe{STRHOR, 0};
        clock_slot(&strobe, -1);                                    // an empty line: the serialisers run out, the window closes
        for (int i = 1; i < SLOTS; i++) clock_slot(nullptr, -1);
        clock_slot(&strobe, -1);
        clock_slot(nullptr, -1, true);                              // clears the collisions
        for (int s = 2; s < SLOTS + 2; s++) { auto w = bus.find(s); clock_slot(w == bus.end() ? nullptr : &w->second, s < SLOTS + 1 ? s : -1); }
        clock_slot(nullptr, -1, true);

        if (same) {
            // Half-brite halves 24 bits here and 12 there, which only the upper nibbles have in common.
            uint32_t mask = bpu == 6 && !ham && !dpf ? 0xF0F0F0 : 0xFFFFFF;
            for (int c = FIRST * 8 + 1; c < SLOTS * 8; c += 2)
                for (int i = 0; i < 2; i++) {
                    uint32_t want = spread(shown_denise[c]) * 17 & mask;
                    if ((shown[c + i] & mask) != want) return fail("denise", n, l, c + i, shown[c + i], want);
                }
            if (clx != clx_denise) return fail("denise CLXDAT", n, l, 0, clx, clx_denise);
            pixels += (SLOTS - FIRST) * 8;
            continue;
        }
        uint32_t hold = 0; int want_clx = 0x8000, live_slot = l.fetches.front().slot + 1;
        bool win_q[5] = {};
        int scroll[2] = {(l.con1 >> 10 & 3) << 6 | (l.con1 & 15) << 2 | (l.con1 >> 8 & 3), (l.con1 >> 14 & 3) << 6 | (l.con1 >> 4 & 15) << 2 | (l.con1 >> 12 & 3)};
        for (int t = FIRST * 8; t < (SLOTS - 1) * 8; t++) {
            int h = t;                                               // slot 1 starts with the counter at 2
            // Bitplanes: which fetch is in the serialiser, and since when.
            int bp = 0;
            for (int p = 0; p < bpu; p++) {
                int since = ((h - 4 - scroll[p & 1]) % period + period) % period;      // pixels since a loading position
                const Line::Fetch* f = nullptr; int x = 0;
                for (int back = 0; back < 3 && !f; back++) {
                    int at = t - since - back * period;               // loaded for pixel at, if a write was there a pixel before, for up to a period
                    for (auto& g : l.fetches)
                        if ((g.slot + 2) * 8 + 3 < at && (g.slot + 2) * 8 + 3 >= at - period) f = &g;
                    if (f) x = (since + back * period) / l.pixel();
                }
                if (f && x < l.width()) bp |= int(f->plane[p] >> (63 - x) & 1) << p;
            }
            bool show = h >= l.start && h < l.stop && t >= live_slot * 8 + 4;
            // Sprites.
            int sp[8], res_bits = l.con3 >> 6 & 3, sw = res_bits == 0 ? (l.pixel() == 1 ? 2 : 4) : res_bits == 1 ? 4 : res_bits == 2 ? 2 : 1;
            for (int i = 0; i < 8; i++) {
                int x = h - 4 - l.spr[i].pos; sp[i] = 0;
                if (l.spr[i].armed && x >= 0 && x / sw < spr_width) { x = 63 - x / sw; sp[i] = int(l.spr[i].a >> x & 1) | int(l.spr[i].b >> x & 1) << 1; }
            }
            int group_on = 4, spr_index = 0, es = (l.con4 >> 4 & 15) << 4, os = (l.con4 & 15) << 4;
            for (int g = 0; g < 4 && group_on == 4; g++) {
                int e = sp[2 * g], o = sp[2 * g + 1];
                if (!e && !o) continue;
                group_on = g;
                spr_index = l.spr[2 * g + 1].attach ? os | o << 2 | e : e ? es | g << 2 | e : os | g << 2 | o;
            }
            // Playfields.
            int odd = (bp & 1) | (bp >> 1 & 2) | (bp >> 2 & 4) | (bp >> 3 & 8), even = (bp >> 1 & 1) | (bp >> 2 & 2) | (bp >> 3 & 4) | (bp >> 4 & 8);
            static const int offset[8] = {0, 2, 4, 8, 16, 32, 64, 128};
            bool two = dpf && even && (!odd || l.con2 & 0x40);
            int index = dpf ? two ? even + offset[l.con3 >> 10 & 7] : odd : bp, prio = dpf && !two ? l.con2 & 7 : l.con2 >> 3 & 7;
            uint32_t c;
            if (!show) hold = pal[0];
            else if (ham) {
                int op = bpu == 8 ? bp & 3 : bp >> 4 & 3, v = bpu == 8 ? bp >> 2 : bp & 15;
                int shift = op == 1 ? 0 : op == 2 ? 16 : 8;
                if (op == 0) hold = pal[(v ^ l.con4 >> 8) & 255];
                else if (bpu == 8) hold = (hold & ~(0xFCu << shift)) | v << 2 << shift;
                else hold = (hold & ~(0xFFu << shift)) | v * 17 << shift;
            } else if (bpu == 6 && !dpf && !(l.con2 & 0x200)) {
                hold = pal[((bp & 31) ^ l.con4 >> 8) & 255];
                if (bp & 32) hold = hold >> 1 & 0x7F7F7F;
            } else hold = pal[(index ^ l.con4 >> 8) & 255];
            c = hold;
            bool ena = l.con0 & 1, black = ena && l.con3 & 0x20, over = ena && l.con3 & 2 && !black;
            if (!show && black) c = 0;
            if (group_on != 4 && (show ? !bp || group_on < prio : over)) c = pal[spr_index];
            if (shown[t + LATENCY] != c) return fail("aga", n, l, t, shown[t + LATENCY], c);
            pixels++;
            // Collisions.
            int en = (l.clxcon >> 6 & 63) | (l.clxcon2 & 0xC0), mv = (l.clxcon & 63) | (l.clxcon2 & 3) << 6, bad = en & (bp ^ mv);
            bool em = !(bad & 0xAA), om = !(bad & 0x55) && (dpf || em);
            if (win_q[3]) {
                bool sg[4]; for (int g = 0; g < 4; g++) sg[g] = sp[2 * g] || (l.clxcon >> (12 + g) & 1 && sp[2 * g + 1]);
                want_clx |= em && om;
                for (int g = 0; g < 4; g++) want_clx |= (om && sg[g]) << (1 + g) | (em && sg[g]) << (5 + g);
                want_clx |= (sg[0] && sg[1]) << 9 | (sg[0] && sg[2]) << 10 | (sg[0] && sg[3]) << 11 | (sg[1] && sg[2]) << 12 |
                            (sg[1] && sg[3]) << 13 | (sg[2] && sg[3]) << 14;
            }
            for (int i = 4; i > 0; i--) win_q[i] = win_q[i - 1];
            win_q[0] = show;
        }
        if (clx != want_clx) return fail("aga CLXDAT", n, l, 0, clx, want_clx);
        seen[std::string(ham ? bpu == 8 ? "HAM8" : "HAM6" : dpf ? "dual" : bpu == 6 && !(l.con2 & 0x200) ? "half-brite" : "plain") + (res == 2 ? " shres" : res ? " hires" : " lores")]++;
    }
    if (!same) {                                                    // reading the palette back
        put(CON2, 0x100);
        for (int i = 0; i < 256; i++)
            for (int loct = 0; loct < 2; loct++) {
                put(CON3, (i >> 5) << 13 | loct << 9);
                clock_slot(nullptr, -1);
                clock_slot(nullptr, -1, false, COLOR + 2 * (i & 31));
                uint32_t c = pal[i] >> (loct ? 0 : 4);
                uint16_t want = (c >> 8 & 0xF00) | (c >> 4 & 0xF0) | (c & 0xF);
                if ((clx & 0xFFF) != want) { printf("colour %d reads %03x, not %03x\n", i, clx & 0xFFF, want); return 1; }
            }
    }
    printf("%s: %d lines, %ld pixels", same ? "denise" : "aga", lines, pixels);
    for (auto& s : seen) printf(", %s %d", s.first.c_str(), s.second);
    puts("");
    return 0;
}
