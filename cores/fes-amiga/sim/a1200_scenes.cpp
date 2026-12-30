// SPDX-License-Identifier: GPL-3.0-or-later
// Random AGA pictures on the whole A1200: DMA, Lisa and the 68EC020 together.
//
//   Va1200_sim_top [--count N] [--seed S]
//
// Every scene has its bitplanes and sprites in chip RAM. A small program in the
// ROM writes the registers from a table and stops. A model then works out the
// picture from the memory and the registers, as the documentation describes them:
// how many bytes a line fetches, where the modulos go, how wide the sprites are.
#include "Va1200_sim_top.h"
#include "Va1200_sim_top___024root.h"
#include "verilated.h"
#include <algorithm>
#include <cstdint>
#include <cstdio>
#include <cstdlib>
#include <string>
#include <vector>

static uint64_t seed = 1;
static uint32_t rnd(uint32_t n) { seed ^= seed << 13; seed ^= seed >> 7; seed ^= seed << 17; return uint32_t(seed >> 32) % n; }
static const int TOP = 60, LINES = 24, LEFT = 0x81 * 4;     // the first pixel that DDFSTRT 38 can show, in 35 ns
static const int VIDEO = 8;                                 // clocks from Lisa's position to video_x and phase
static uint32_t frame[320][1824];

int main(int argc, char** argv) {
    int count = 40;
    for (int i = 1; i + 1 < argc; i += 2) {
        std::string a = argv[i];
        if (a == "--count") count = atoi(argv[i + 1]);
        else if (a == "--seed") seed = strtoull(argv[i + 1], nullptr, 0) * 0x9E3779B97F4A7C15ull + 1;
        else { printf("unknown option %s\n", a.c_str()); return 2; }
    }
    int modes[3][3] = {};
    for (int n = 0; n < count; n++) {
        // The scene. --------------------------------------------------------------------
        int res = rnd(3), wide = rnd(4), spr_wide = rnd(4);
        int bits = wide == 0 ? 16 : wide == 3 ? 64 : 32, spr_bits = spr_wide == 0 ? 16 : spr_wide == 3 ? 64 : 32;
        int pixel = 4 >> res, slots = bits * pixel / 8;              // slots per fetch of one plane
        int planes = 1 + rnd(slots >= 8 ? 8 : slots), unit = std::max(slots, 8);
        bool bscan = rnd(6) == 0, sscan = rnd(4) == 0;
        int fmode = wide | spr_wide << 2 | bscan << 14 | sscan << 15;
        int con0 = (planes == 8 ? 0x10 : planes << 12) | (res == 1) << 15 | (res == 2) << 6 | 1;
        int start = 0x38, stop = start + 8 * (4 + rnd(16));
        if (slots == 4 && rnd(2)) { start = 0x3C; stop += 4; }       // the usual high resolution fetch
        int units = (stop - start + unit - 1) / unit + 1;             // the unit after DDFSTOP is the last one
        int fetches = units * unit / slots, bytes = fetches * bits / 8;
        int scroll[2] = {int(rnd(bits * pixel)), int(rnd(bits * pixel))};
        if (rnd(2)) scroll[0] = scroll[1] = 0;
        auto con1_of = [](int s) { return (s >> 2 & 15) | (s & 3) << 8 | (s >> 6 & 3) << 10; };
        int con1 = con1_of(scroll[0]) | con1_of(scroll[1]) << 4 & 0xF0 | (con1_of(scroll[1]) & 0xF00) << 4;
        // Lisa has the first fetch of all planes after plane 1's slot, and shows it when its counter comes past the scroll,
        // but not in the first low resolution pixel.
        int left[2], ready = (start + std::min(slots, 8)) * 8, period = bits * pixel;
        for (int i = 0; i < 2; i++) left[i] = ready + 4 + ((scroll[i] - ready) % period + period) % period;
        int mod[2]; for (int& m : mod) m = (int(rnd(9)) - 4) * 8;
        int prio = rnd(5);
        int stop_h = 0x1C1 * 4;

        VerilatedContext ctx; ctx.randReset(2); ctx.randSeed(int(rnd(1 << 30)));
        Va1200_sim_top t{&ctx};
        auto& r = *t.rootp;
        std::vector<uint8_t> ram(1 << 21);
        auto word = [&](uint32_t a, int v) { ram[a] = v >> 8; ram[a + 1] = v; };
        uint32_t base[8];
        for (int p = 0; p < 8; p++) {
            base[p] = 0x40000 + p * 0x10000 + 8 * rnd(100);
            for (int i = -0x1000; i < 0x4000; i++) ram[base[p] + i] = rnd(4) ? rnd(256) : 0;
        }
        struct Sprite { int x, y, h; bool attach, twice; uint32_t at; } spr[8];
        uint32_t next = 0x10000;
        for (Sprite& s : spr) {
            int step = spr_bits / 8;
            s.twice = sscan && rnd(2);
            s.x = LEFT + rnd(sscan ? 500 : 1200); s.y = TOP - 4 + rnd(16); s.h = 1 + rnd(12); s.attach = rnd(3) == 0; s.at = next;
            int bottom = s.y + s.h * (s.twice ? 2 : 1), sh = s.x - 4;
            word(next, (s.y & 255) << 8 | (sh >> 3 & 0xFF) | (s.twice ? 0x80 : 0)); next += step;
            word(next, (bottom & 255) << 8 | s.attach << 7 | (sh & 3) << 3 | (sh >> 2 & 1)); next += step;
            for (int i = 0; i < s.h * 2 * step; i++) ram[next++] = rnd(256);
            next += 2 * step + 8; next = (next + 15) & ~15u;           // the next control words are zero
        }

        // Registers, and the program that writes them.
        std::vector<int> table;
        auto put = [&](int reg, int v) { table.push_back(reg); table.push_back(v & 0xFFFF); };
        auto ptr = [&](int reg, uint32_t a) { put(reg, a >> 16); put(reg + 2, a & 0xFFFF); };
        uint32_t pal[256];
        for (int bank = 0; bank < 8; bank++)
            for (int loct = 0; loct < 2; loct++) {
                put(0x106, bank << 13 | loct << 9 | 0x0C00);
                for (int i = 0; i < 32; i++) {
                    int v = rnd(4096); uint32_t s = (v & 0xF00) << 8 | (v & 0xF0) << 4 | (v & 15);
                    put(0x180 + 2 * i, v);
                    pal[bank * 32 + i] = loct ? (pal[bank * 32 + i] & 0xF0F0F0) | s : s << 4;
                }
            }
        put(0x106, 0x0C40);                                          // sprites in low resolution
        put(0x100, con0); put(0x102, con1); put(0x104, prio << 3 | 0x200); put(0x10C, 0x0011); put(0x1FC, fmode);
        put(0x08E, TOP << 8 | 0x81); put(0x090, (TOP + LINES) << 8 | 0xC1); put(0x1E4, 0x2000);
        put(0x092, start); put(0x094, stop); put(0x108, mod[0]); put(0x10A, mod[1]);
        for (int p = 0; p < 8; p++) ptr(0x0E0 + 4 * p, base[p]);
        for (int i = 0; i < 8; i++) ptr(0x120 + 4 * i, spr[i].at);
        put(0x096, 0x83A0);                                          // DMA: bitplanes, Copper, sprites
        ptr(0x080, 0x8000); put(0x088, 0);
        uint32_t cop = 0x8000;                                       // the Copper sets the pointers in every frame
        auto copper = [&](int a, int b) { word(cop, a); word(cop + 2, b); cop += 4; };
        for (int p = 0; p < 8; p++) { copper(0x0E0 + 4 * p, base[p] >> 16); copper(0x0E2 + 4 * p, base[p] & 0xFFFF); }
        for (int i = 0; i < 8; i++) { copper(0x120 + 4 * i, spr[i].at >> 16); copper(0x122 + 4 * i, spr[i].at & 0xFFFF); }
        copper(0xFFFF, 0xFFFE);
        std::vector<uint16_t> rom(1 << 18, 0xFFFF);
        const uint16_t program[] = {0x0000, 0x4000, 0x00F8, 0x0008,  // stack, start
            // Empty places, and the CIAs' with neither of them selected, still end a cycle:
            // tst.b $A03000; tst.b $BF3000; tst.b $600000
            0x4A39, 0x00A0, 0x3000, 0x4A39, 0x00BF, 0x3000, 0x4A39, 0x0060, 0x0000,
            0x41F9, 0x00F8, 0x0100, 0x43F9, 0x00DF, 0xF000,          // lea table,a0; lea $DFF000,a1
            0x3018, 0x6B06, 0x3398, 0x0000, 0x60F6,                  // 1: move.w (a0)+,d0; bmi 2; move.w (a0)+,(a1,d0.w); bra 1
            0x60FE};                                                 // 2: bra 2
        std::copy(std::begin(program), std::end(program), rom.begin());
        std::copy(table.begin(), table.end(), rom.begin() + 0x80);
        for (int i = 0; i < 1 << 17; i++) r.a1200_sim_top__DOT__rom[i] = rom[2 * i] << 16 | rom[2 * i + 1];
        for (int i = 0; i < 1 << 18; i++) { uint64_t v = 0; for (int b = 0; b < 8; b++) v = v << 8 | ram[8 * i + b]; r.a1200_sim_top__DOT__ram[i] = v; }

        t.ntsc = 0; t.fast_ram = 0; t.fd_disk_in = 0; t.fd_protect = 0; t.fd_raw = 0; t.fd_ack = 0; t.fd_rdata = 0; t.hd_present = 0; t.hd_done = t.hd_buf_we = 0; t.hd_buf_addr = 0; t.key_valid = t.key_up = t.key_code = 0;
        t.joy0_n = t.joy1_n = 15; t.fire0_n = t.fire1_n = 3; t.rst = 1; t.clk = 0;
        // The second full frame counts; it only needs its upper part.
        int frames = 0, last_y = 0;
        for (uint64_t c = 0; !(frames == 2 && last_y > TOP + LINES + 2); c++) {
            if (c == 64) t.rst = 0;
            t.clk = 0; t.eval();
            int y = t.video_y; if (y < last_y) frames++; last_y = y;
            if (y < 320) frame[y][(t.video_x * 2 + !(t.phase & 1)) % 1824] = t.rgb;
            t.clk = 1; t.eval();
            if (c > 5000000) { puts("no picture"); return 1; }
        }

        // The picture that should be there. ------------------------------------------------
        long offset[2] = {0, 0};
        for (int y = 0; y < LINES; y++) {
            static uint32_t want[2048];
            for (int h = LEFT; h < stop_h; h++) {
                int bp = 0;
                for (int p = 0; p < planes; p++) {
                    int x = h - left[p & 1]; if (x < 0) continue;
                    x /= pixel; if (x >= bytes * 8) continue;
                    bp |= (ram[base[p] + offset[p & 1] + (x >> 3)] >> (7 - (x & 7)) & 1) << p;
                }
                int color = bp, group = 4;
                for (int g = 0; g < 4 && group == 4; g++) {
                    int v[2];
                    for (int i = 0; i < 2; i++) {
                        const Sprite& s = spr[2 * g + i];
                        int row = TOP + y - s.y; if (s.twice) row = row < 0 ? -1 : row >> 1;
                        int x = (h - s.x); v[i] = 0;
                        if (row < 0 || row >= s.h || x < 0 || x >= spr_bits * 4) continue;
                        x >>= 2;
                        uint32_t a = s.at + (2 + 2 * row) * spr_bits / 8 + (x >> 3);
                        v[i] = (ram[a] >> (7 - (x & 7)) & 1) | (ram[a + spr_bits / 8] >> (7 - (x & 7)) & 1) << 1;
                    }
                    if (!v[0] && !v[1]) continue;
                    group = g;
                    const Sprite& odd = spr[2 * g + 1];              // once it has ended, its new control word is zero
                    bool attach = odd.attach && TOP + y < odd.y + odd.h * (odd.twice ? 2 : 1);
                    if (!bp || g < prio) color = 16 + (attach ? v[1] << 2 | v[0] : g << 2 | (v[0] ? v[0] : v[1]));
                }
                want[h] = pal[color];
            }
            for (int h = LEFT; h < stop_h; h++)
                if (frame[TOP + y][h + VIDEO] != want[h]) {
                    printf("scene %d, line %d, pixel %d: %06x, not %06x\n", n, y, h - LEFT, frame[TOP + y][h + VIDEO], want[h]);
                    printf(" con0 %04x con1 %04x fmode %04x ddf %02x %02x mod %d %d priority %d, %d fetches\n", con0, con1, fmode, start, stop, mod[0], mod[1], prio, fetches);
                    for (auto& p : spr) printf(" sprite x %d y %d h %d attach %d twice %d\n", p.x - LEFT, p.y - TOP, p.h, p.attach, p.twice);
                    if (getenv("DBG")) for (int q = h - 8; q < h + 160; q += pixel) { int g = -1, w = -1; for (int k = 0; k < 256; k++) { if (pal[k] == frame[TOP + y][q + VIDEO]) g = k; if (pal[k] == want[q]) w = k; } printf(" %d:%x/%x", q - LEFT, g, w); }
                    int best = 0, at = 0;                            // where the line would fit best
                    for (int k = -300; k < 300; k++) {
                        int same = 0; for (int q = LEFT; q < stop_h; q++) same += q + k < 1824 && frame[TOP + y][q + k] == want[q];
                        if (same > best) { best = same; at = k; }
                    }
                    printf(" %d of %d pixels agree at a distance of %d\n", best, stop_h - LEFT, at);
                    return 1;
                }
            for (int i = 0; i < 2; i++) offset[i] += bytes + (bscan ? mod[y & 1] : mod[i]);
        }
        modes[res][wide == 0 ? 0 : wide == 3 ? 2 : 1]++;
    }
    printf("%d scenes", count);
    const char* names[3] = {"lores", "hires", "shres"};
    for (int i = 0; i < 3; i++) printf(", %s %d/%d/%d", names[i], modes[i][0], modes[i][1], modes[i][2]);
    puts(" with 16/32/64 bits a fetch");
    return 0;
}
