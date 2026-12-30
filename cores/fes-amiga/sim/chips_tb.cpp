// SPDX-License-Identifier: GPL-3.0-or-later
// Self-checking tests of the A500's chips, without a processor or any ROM.
//
//   chips_tb [--ntsc] [--ecs] [--count N] [--seed N] [--dump DIR] test...
//
// No expected result comes from the RTL. Most come from models written from the
// Hardware Reference Manual: a software blitter, a software display, an MFM
// coder and so on. Where the manual is silent, photographs of real A500s decide
// (../docs/accuracy.md). --count sets the number of random blits, lines and
// scenes. --dump saves the pictures of failing display scenes, mine beside the
// model's. --ecs makes the machine an A500+ with 2 MiB of chip RAM, for all tests.
#include "bus.h"
#include "models.h"
#include <algorithm>
#include <cstring>
#include <map>

static int checks, failures, count = 0;
static uint32_t seed = 1;
static bool ntsc = false, ecs = false;
static std::string dump;

#define CHECK(ok, ...)                                                        \
    do {                                                                      \
        checks++;                                                             \
        if (!(ok) && ++failures <= 20) {                                      \
            printf("  FAIL %s:%d ", __func__, __LINE__);                      \
            printf(__VA_ARGS__);                                              \
            putchar('\n');                                                    \
        }                                                                     \
    } while (0)

enum {
    DMACONR = 0x002, VPOSR = 0x004, VHPOSR = 0x006, JOY0DAT = 0x00a, JOY1DAT = 0x00c, ADKCONR = 0x010,
    POT0DAT = 0x012, POTGOR = 0x016, SERDATR = 0x018, DSKBYTR = 0x01a, INTENAR = 0x01c, INTREQR = 0x01e,
    DSKPT = 0x020, DSKLEN = 0x024, VPOSW = 0x02a, COPCON = 0x02e, SERDAT = 0x030, SERPER = 0x032,
    POTGO = 0x034, JOYTEST = 0x036, BLTCON0 = 0x040, BLTCON1 = 0x042, BLTAFWM = 0x044, BLTALWM = 0x046,
    BLTCPT = 0x048, BLTBPT = 0x04c, BLTAPT = 0x050, BLTDPT = 0x054, BLTSIZE = 0x058, BLTCMOD = 0x060,
    BLTBMOD = 0x062, BLTAMOD = 0x064, BLTDMOD = 0x066, BLTCDAT = 0x070, BLTBDAT = 0x072, BLTADAT = 0x074,
    DSKSYNC = 0x07e, COP1LC = 0x080, COP2LC = 0x084, COPJMP1 = 0x088, DIWSTRT = 0x08e, DIWSTOP = 0x090,
    DDFSTRT = 0x092, DDFSTOP = 0x094, DMACON = 0x096, INTENA = 0x09a, INTREQ = 0x09c, ADKCON = 0x09e,
    AUD0 = 0x0a0, BPL1PT = 0x0e0, BPLCON0 = 0x100, BPLCON1 = 0x102, BPLCON2 = 0x104, BPL1MOD = 0x108,
    BPL2MOD = 0x10a, SPR0PT = 0x120, COLOR = 0x180
};
enum { PRA = 0, PRB = 0x100, DDRA = 0x200, DDRB = 0x300, TALO = 0x400, TAHI = 0x500, TBLO = 0x600, TBHI = 0x700,
       TODLO = 0x800, TODMID = 0x900, TODHI = 0xa00, SDR = 0xc00, ICR = 0xd00, CRA = 0xe00, CRB = 0xf00 };
static const uint32_t A8520 = Amiga::CIAA, B8520 = Amiga::CIAB;

// Beam: frame and line lengths, identification, counters. ------------------------------
static void beam() {
    Amiga a(ntsc);
    auto edge = [&](const char *what, auto pin) {        // colour clocks to the next falling edge
        const uint64_t from = a.cck();
        bool was = pin();
        const bool found = a.until([&] { const bool now = pin(), fell = was && !now; was = now; return fell; }, 200000);
        CHECK(found, "no %s", what);
        return int(a.cck() - from);
    };
    auto vs = [&] { return bool(a.t->vsync_n); };
    auto hs = [&] { return bool(a.t->hsync_n); };
    CHECK((a.reg(VPOSR) >> 8 & 0x7f) == ((ntsc ? 0x10 : 0x00) | (ecs ? 0x20 : 0x00)), "Agnus says %04x", a.reg(VPOSR));

    // Without interlace every frame is a long one. An NTSC line has 227.5
    // colour clocks on average, so lines of 227 and 228 alternate.
    const int lines = ntsc ? 263 : 313;
    a.reg(BPLCON0, 0x0200);
    a.next_frame(); edge("vsync", vs); edge("vsync", vs);
    const int f1 = edge("vsync", vs), f2 = edge("vsync", vs);
    CHECK(f1 + f2 == (ntsc ? 2 * lines * 455 / 2 : 2 * lines * 227), "two frames take %d colour clocks", f1 + f2);
    edge("hsync", hs);
    int total = 0;
    for (int i = 0; i < 20; i++) {
        const int n = edge("hsync", hs);
        CHECK(n == 227 || (ntsc && n == 228), "a line takes %d", n);
        total += n;
    }
    CHECK(total == (ntsc ? 4550 : 4540), "20 lines take %d", total);

    // The counter reads as it runs, line by line.
    for (int i = 0; i < 40; i++) {
        const int len = 227;
        const uint16_t v0 = a.reg(VHPOSR); const uint64_t c0 = a.cck();
        a.idle(7 + i * 5);
        const uint16_t v1 = a.reg(VHPOSR); const int passed = a.cck() - c0;
        const int h0 = v0 & 255, h1 = v1 & 255, dy = ((v1 >> 8) - (v0 >> 8)) & 255;
        const int moved = dy * len + h1 - h0;
        CHECK(moved == passed || (ntsc && dy && moved == passed - 1) || dy > 2, "beam moved %d in %d", moved, passed);
    }

    // Interlace: 625 or 525 lines in two frames whose syncs are equally far apart.
    a.reg(BPLCON0, 0x0204);
    a.next_frame(); a.next_frame(); edge("vsync", vs);
    const int i1 = edge("vsync", vs), i2 = edge("vsync", vs);
    const int half = ntsc ? 525 * 455 / 4 : 625 * 227 / 2;
    CHECK(i1 >= half && i1 <= half + 1 && i2 >= half && i2 <= half + 1, "fields take %d and %d", i1, i2);
    const bool l0 = a.reg(VPOSR) >> 15; a.next_frame();
    const bool l1 = a.reg(VPOSR) >> 15; a.next_frame();
    CHECK(l0 != l1 && l0 == bool(a.reg(VPOSR) >> 15), "LOF does not alternate");
}

// Memory map: overlay, byte lanes, slow RAM, mirrors, empty space. -------------------------
static void memory() {
    Amiga a(ntsc);
    CHECK(a.rd(0x000000) == 0 && a.rd(0x001234) == 0x091a, "no ROM at 0 after reset");
    CHECK(a.rd(0xf81234) == 0x091a, "no ROM at F80000");
    a.wr(0x001234, 0xbeef);
    a.wb(A8520 + DDRA, 3); a.wb(A8520 + PRA, 2);                  // overlay off, LED dark
    CHECK(!a.t->power_led, "LED is bright");
    a.wb(A8520 + PRA, 0);
    CHECK(a.t->power_led, "LED is dark");
    CHECK(a.rd(0x001234) == 0x091a || a.rd(0x001234) == 0, "ROM still there");
    a.wr(0x001234, 0x1122); a.wb(0x001234, 0xaa);
    CHECK(a.rd(0x001234) == 0xaa22, "upper byte write");
    a.wb(0x001235, 0xbb);
    CHECK(a.rd(0x001234) == 0xaabb && a.rb(0x001234) == 0xaa && a.rb(0x001235) == 0xbb, "lower byte write");
    a.wr(0x081234, 0x6677);
    CHECK(a.rd(0x001234) == (ecs ? 0xaabb : 0x6677), "512 KiB of chip RAM repeat, 2 MiB do not");
    a.wr(0x001234, 0xaabb);
    a.wr(0xc01234, 0x5555);
    CHECK(a.rd(0xc01234) == 0x5555 && a.rd(0x001234) == 0xaabb, "slow RAM is its own");
    a.reg(INTENA, 0x7fff); a.wr(0xc80000 + INTENA, 0x8004);
    CHECK(a.reg(INTENAR) == 0x0004 && a.rd(0xdc0000 - 0x1000 + INTENAR) == 0x0004, "registers repeat");
    CHECK(a.rd(0xe80000) == 0xffff, "nothing on the expansion bus");
    Amiga b(ntsc, false);
    b.reg(INTENA, 0x7fff); b.wr(0xc00000 + INTENA, 0x8008);
    CHECK(b.reg(INTENAR) == 0x0008, "without slow RAM the registers fill C00000");
}

// Blitter against the software model. ---------------------------------------------------------
static bool blit_done(Amiga &a) {
    for (int i = 0; i < 100000; i++)
        if (!(a.reg(DMACONR) & 0x4000)) { a.idle(8); return true; }     // BBUSY ends ahead of the last word
    return false;
}
static void start_blit(Amiga &a, const Blit &b) {
    a.reg(BLTCON0, b.con0); a.reg(BLTCON1, b.con1); a.reg(BLTAFWM, b.afwm); a.reg(BLTALWM, b.alwm);
    const int pt[4] = {BLTAPT, BLTBPT, BLTCPT, BLTDPT}, mod[4] = {BLTAMOD, BLTBMOD, BLTCMOD, BLTDMOD};
    for (int ch = 0; ch < 4; ch++) { a.ptr(pt[ch], b.pt[ch]); a.reg(mod[ch], b.mod[ch]); }
    // BLTBDAT goes through the shifter as it is written; writing it twice
    // leaves the same word on both sides.
    a.reg(BLTADAT, b.adat); a.reg(BLTBDAT, b.bdat); a.reg(BLTBDAT, b.bdat); a.reg(BLTCDAT, b.cdat);
    a.reg(BLTSIZE, (b.h & 0x3ff) << 6 | (b.w & 63));
}
static void blitter() {
    Amiga a(ntsc);
    Random r(seed);
    a.wb(A8520 + DDRA, 3); a.wb(A8520 + PRA, 2);
    std::vector<uint16_t> m(1 << 18);
    for (size_t i = 0; i < m.size(); i++) a.ram()[i] = m[i] = r.next();
    a.reg(DMACON, 0x8240);
    auto same = [&](const char *what, int n, const Blit &b) {
        for (size_t i = 0; i < m.size(); i++)
            if (a.ram()[i] != m[i]) {
                CHECK(false, "%s %d: %05zx is %04x, not %04x (con %04x %04x size %dx%d)", what, n, i * 2, a.ram()[i], m[i],
                      b.con0, b.con1, b.w, b.h);
                for (size_t j = 0; j < m.size(); j++) m[j] = a.ram()[j];
                return;
            }
        checks++;
    };
    for (int n = 0; n < (count ? count : 1500); n++) {
        Blit b;
        b.con0 = r.next(); b.con1 = r.next() & 0xf002;
        if (r.below(3) == 0) b.con1 |= (r.below(2) ? 0x08 : 0x10) | (r.below(2) ? 4 : 0);
        b.afwm = r.below(2) ? 0xffff : r.next(); b.alwm = r.below(2) ? 0xffff : r.next();
        b.adat = r.next(); b.bdat = r.next(); b.cdat = r.next();
        for (int ch = 0; ch < 4; ch++) {
            b.pt[ch] = 0x8000 + (r.next() & (r.below(4) ? 0x3fffe : 0x3fe));   // now and then they overlap
            b.mod[ch] = int(r.below(65)) * 2 - 64;
        }
        b.w = 1 + r.below(12); b.h = 1 + r.below(9);
        start_blit(a, b);
        CHECK(blit_done(a), "blit %d never ends", n);
        const bool zero = b.run(m);
        if (!(b.con1 & 0x18)) CHECK(bool(a.reg(DMACONR) & 0x2000) == zero, "blit %d: BZERO", n);
        same("blit", n, b);
    }
    // Lines in all directions, solid, dotted once per row, and exclusive or.
    for (int n = 0; n < (count ? count : 1500) / 4; n++) {
        const int stride = 40, x0 = r.below(320), y0 = r.below(200), x1 = r.below(320), y1 = r.below(200);
        const bool dot = r.below(3) == 0, invert = r.below(3) == 0;
        const Blit b = Blit::line(0x20000, stride, x0, y0, x1, y1, dot, invert);
        start_blit(a, b);
        CHECK(blit_done(a), "line %d never ends", n);
        draw_line(m, 0x20000, stride, x0, y0, x1, y1, dot, invert);
        same("line", n, b);
    }
    // Words per time: the Hardware Manual's cycle diagrams.
    static const int per_word[16] = {2, 2, 2, 3, 3, 3, 3, 4, 2, 2, 2, 3, 3, 3, 3, 4};
    a.reg(INTENA, 0x7fff); a.reg(INTENA, 0xc040);
    for (int use = 1; use < 16; use++) {
        int took[2];
        for (int k = 0; k < 2; k++) {
            Blit b;
            b.con0 = use << 8 | 0xf0; b.w = 16; b.h = 8 + 8 * k;
            for (int ch = 0; ch < 4; ch++) b.pt[ch] = 0x10000 + ch * 0x2000;
            a.reg(INTREQ, 0x0040);
            a.until([&] { return a.t->video_y == 100 && a.t->video_x == 0; }, 80000);   // same refresh slots
            start_blit(a, b);
            const uint64_t from = a.cck();
            a.until([&] { return a.t->o_ipl_n != 7; }, 10000);     // off the bus, or it would cost the blitter slots
            took[k] = a.cck() - from;
            a.idle(8);
            b.run(m);
        }
        const int words = took[1] - took[0], expect = 128 * per_word[use];
        CHECK(words >= expect && words <= expect + 16, "channels %x: 128 words take %d, not %d", use, words, expect);
    }
}

// Display against the software renderer. ----------------------------------------------------------
static void display() {
    Amiga a(ntsc);
    a.wb(A8520 + DDRA, 3); a.wb(A8520 + PRA, 2);
    for (int n = 0; n < (count ? count : 16); n++) {
        Random r(seed + n);
        Scene s(r, ntsc);
        a.reg(DMACON, 0x7fff); a.reg(INTENA, 0x7fff);
        for (size_t i = 0; i < s.ram.size(); i++) a.ram()[i] = s.ram[i];
        for (auto &w : s.regs) a.reg(w.first, w.second);
        a.ptr(COP1LC, s.copper); a.reg(COPJMP1, 0); a.reg(DMACON, 0x83a0);
        a.next_frame(); a.next_frame(); a.next_frame();
        const std::vector<uint16_t> want = s.render();
        int bad = 0, fx = 0, fy = 0;
        for (int y = 0; y < Amiga::HEIGHT; y++)
            for (int x = 0; x < Amiga::WIDTH; x++) {
                const size_t i = y * Amiga::WIDTH + x;
                if (want[i] != Scene::DONT_CARE && a.last_frame[i] != want[i] && !bad++) { fx = x; fy = y; }
            }
        CHECK(!bad, "scene %d (%s): %d pixels differ, first %d,%d is %03x, not %03x", n, s.name().c_str(), bad, fx, fy,
              a.last_frame[fy * Amiga::WIDTH + fx], want[fy * Amiga::WIDTH + fx]);
        if (bad && !dump.empty()) save_ppm(dump + "/scene" + std::to_string(n) + ".ppm", a.last_frame, want);
    }
}

// BPLCON0 written in the middle of a line, as photographs show it (vAmigaTS hilo, resmod3 and overscan5). The
// strings are 14 MHz pixels; the first two are the last ones of the old mode.
static void modes() {
    Amiga a(ntsc);
    a.wb(A8520 + DDRA, 3); a.wb(A8520 + PRA, 2);
    auto expect = [&](const char *what, uint16_t data, uint16_t before, uint16_t after, const std::string &want) {
        const int line = 0x60, slot = 0x92;
        const uint16_t list[] = {
            DDFSTRT, 0x38, DDFSTOP, 0xd0, DIWSTRT, 0x2c81, DIWSTOP, 0x2cc1, BPL1PT, 0, BPL1PT + 2, 0x8000, COLOR + 2, 0xfff,
            line << 8 | 1, 0xfffe, BPLCON0, before, line << 8 | (slot - 2) | 1, 0xfffe, BPLCON0, after,
            (line + 1) << 8 | 1, 0xfffe, BPLCON0, 0x0200, 0xffff, 0xfffe};
        for (size_t i = 0; i < sizeof list / 2; i++) a.ram()[0x1000 + i] = list[i];
        for (int i = 0; i < 0x40; i++) a.ram()[0x4000 + i] = data;
        a.reg(BPLCON0, 0x0200); a.ptr(COP1LC, 0x2000); a.reg(DMACON, 0x8380);
        a.next_frame(); a.next_frame(); a.next_frame();
        std::string got;
        for (size_t i = 0; i < want.size(); i++) got += a.last_frame[line * Amiga::WIDTH + 4 * slot + 4 + i] ? '#' : '.';
        CHECK(got == want, "%s: %s, not %s", what, got.c_str(), want.c_str());
    };
    // Low resolution shows 1010... as pairs, high resolution as single pixels.
    expect("high resolution on, 1010", 0xaaaa, 0x1200, 0x9200, "..#...#.#.#.#.#.......");
    expect("high resolution on, 0101", 0x5555, 0x1200, 0x9200, "##..#....#.#.#.#......");
    expect("high resolution off", 0xaaaa, 0x9200, 0x1200, "######..##..##........");
    // The words are 32 pixels long and start with the display window, at pixel 262. What the serialiser has at the
    // switch, in pixel 590, lasts until 614.
    expect("bitplanes off", 0xffff, 0x1200, 0x0200, "##########################......");
}

// Copper: WAIT, SKIP, jumps, the danger bit, and where on the line a MOVE lands. ------------------
static void copper() {
    Amiga a(ntsc);
    a.wb(A8520 + DDRA, 3); a.wb(A8520 + PRA, 2);
    std::map<int, std::vector<std::pair<int, int>>> writes;       // line and slot of every colour write
    int frame_no = -1;
    a.on_clock = [&] {
        if (a.frames == frame_no && a.t->phase == 7 && a.t->dbg_rga_we && a.t->dbg_owner != 4 && a.t->dbg_rga >= 0xc0)
            writes[a.t->dbg_rga - 0xc0].push_back({a.t->video_y, a.t->dbg_hpos});
    };
    const uint16_t list[] = {
        0x2c01, 0xfffe, COLOR + 2, 0x001,                          // start of line 44
        0x5061, 0xfffe, COLOR + 4, 0x002,                          // slot 60 hex of line 80
        0x5041, 0xffff, COLOR + 6, 0x003,                          // skip: the beam is past it
        0xf041, 0xffff, COLOR + 8, 0x004,                          // no skip
        0x00a1, 0x80fe, COLOR + 10, 0x005,                         // any line, slot A0 hex
        0x0040, 0x1234,                                            // BLTCON0 needs the danger bit: stops
        COLOR + 12, 0x006, 0xffff, 0xfffe};
    for (size_t i = 0; i < sizeof list / 2; i++) a.ram()[0x1000 + i] = list[i];
    a.reg(COPCON, 0); a.ptr(COP1LC, 0x2000); a.reg(DMACON, 0x8280);
    a.next_frame(); a.next_frame(); frame_no = a.frames; a.next_frame();
    auto once = [&](int c, int line, int slot) {
        CHECK(writes[c].size() == 1 && writes[c][0].first == line && (slot < 0 || writes[c][0].second == slot),
              "colour %d: %zu writes, first in line %d slot %x", c, writes[c].size(), writes[c].empty() ? -1 : writes[c][0].first,
              writes[c].empty() ? -1 : writes[c][0].second);
    };
    once(1, 44, -1); once(2, 80, 0x62); once(4, 80, -1); once(5, 80, 0xa2);
    CHECK(writes[3].empty(), "SKIP did not skip"); CHECK(writes[6].empty(), "the danger bit does not stop the Copper");
    a.reg(COPCON, 2); a.next_frame(); writes.clear(); frame_no = a.frames; a.next_frame();
    once(6, 80, -1);
    // Two lists: the first jumps to the second through COPJMP2.
    const uint16_t jump[] = {COP2LC, 0, COP2LC + 2, 0x3000, 0x6001, 0xfffe, 0x08a, 0, COLOR + 14, 0x007, 0xffff, 0xfffe};
    const uint16_t second[] = {0x7001, 0xfffe, COLOR + 16, 0x008, 0xffff, 0xfffe};
    for (size_t i = 0; i < sizeof jump / 2; i++) a.ram()[0x1000 + i] = jump[i];
    for (size_t i = 0; i < sizeof second / 2; i++) a.ram()[0x1800 + i] = second[i];
    a.next_frame(); writes.clear(); frame_no = a.frames; a.next_frame();
    CHECK(writes[7].empty(), "the first list went on after the jump"); once(8, 0x70, -1);
}

// Audio: DMA, periods, volume, stereo sides, interrupts and modulation. ------------------------------
static void audio() {
    Amiga a(ntsc);
    a.wb(A8520 + DDRA, 3); a.wb(A8520 + PRA, 2);
    const auto &left = a.t->rootp->a500_sim_top__DOT__machine__DOT__pa_l;
    const auto &right = a.t->rootp->a500_sim_top__DOT__machine__DOT__pa_r;
    auto level = [](int v) { return v & 0x4000 ? v - 0x8000 : v & 0x7fff; };
    struct Step { uint64_t at; int value; };
    std::vector<Step> steps; bool on_right = false; int last = 0;
    a.on_clock = [&] {
        const int v = level(on_right ? right : left);
        if (v != last) steps.push_back({a.clocks, last = v});
    };
    static const int8_t wave[8] = {127, -128, 64, -1, 5, -77, 100, 33};
    for (int i = 0; i < 4; i++) a.ram()[0x4000 + i] = uint8_t(wave[2 * i]) << 8 | uint8_t(wave[2 * i + 1]);
    a.reg(INTENA, 0x7fff);
    for (int ch = 0; ch < 4; ch++) {
        const int r = AUD0 + 16 * ch, period = 124 + 50 * ch, volume = 64 - 13 * ch;
        on_right = ch == 1 || ch == 2;
        a.ptr(r, 0x8000); a.reg(r + 4, 4); a.reg(r + 6, period); a.reg(r + 8, volume);
        a.reg(INTREQ, 0x7fff); steps.clear(); last = level(on_right ? right : left);
        a.reg(DMACON, 0x8200 | 1 << ch);
        a.idle(period * 8 * 4 + 600);
        CHECK(steps.size() >= 26, "channel %d: %zu steps", ch, steps.size());
        size_t i = 0;
        while (i < steps.size() && steps[i].value != wave[0] * volume) i++;
        for (int k = 0; k < 20 && i + k + 1 < steps.size(); k++) {
            const Step &s = steps[i + k], &e = steps[i + k + 1];
            CHECK(s.value == wave[k % 8] * volume, "channel %d sample %d is %d", ch, k, s.value);
            CHECK(e.at - s.at == uint64_t(period) * 8, "channel %d sample %d lasts %d clocks", ch, k, int(e.at - s.at));
        }
        CHECK(a.reg(INTREQR) & 0x80 << ch, "channel %d: no interrupt", ch);
        a.reg(DMACON, 1 << ch); a.idle(period * 6);
        // Without DMA the processor feeds the channel, one word per interrupt.
        a.reg(INTREQ, 0x7fff); steps.clear();
        a.reg(r + 10, 0x40c0);
        CHECK(a.until([&] { return steps.size() >= 2; }, period * 6), "channel %d: no output by hand", ch);
        if (steps.size() >= 2)
            CHECK(steps[0].value == 0x40 * volume && steps[1].value == -0x40 * volume, "channel %d plays %d %d", ch,
                  steps[0].value, steps[1].value);
        CHECK(a.reg(INTREQR) & 0x80 << ch, "channel %d: no interrupt by hand", ch);
        a.idle(period * 6);
        // Back to silence, or its level stays on the output.
        a.reg(r + 8, 0);
    }
    // Channel 0 sets channel 1's volume and is silent itself.
    a.ram()[0x4100] = 64; a.ram()[0x4101] = 16; a.ram()[0x4200] = 0x2020;
    on_right = true;
    a.ptr(AUD0, 0x8200); a.reg(AUD0 + 4, 2); a.reg(AUD0 + 6, 1000); a.reg(AUD0 + 8, 64);
    a.ptr(AUD0 + 16, 0x8400); a.reg(AUD0 + 20, 1); a.reg(AUD0 + 22, 200); a.reg(AUD0 + 24, 0);
    a.reg(ADKCON, 0x8001); steps.clear();
    a.reg(DMACON, 0x8203); a.idle(20000);
    int loud = 0, soft = 0;
    for (auto &s : steps) { loud += s.value == 32 * 64; soft += s.value == 32 * 16; }
    CHECK(loud >= 3 && soft >= 3, "volume modulation: %d loud, %d soft", loud, soft);
    a.reg(DMACON, 0x000f); a.reg(ADKCON, 0x00ff);
    // The last word of a block earns an interrupt, which comes when the next word
    // begins to play. If the DMA is off by then, it comes when the DMA starts again.
    for (int words : {1, 1000}) {
        a.ptr(AUD0, 0x8000); a.reg(AUD0 + 4, words); a.reg(AUD0 + 6, 200); a.reg(AUD0 + 8, 0);
        a.reg(DMACON, 0x8201); a.idle(3000);
        a.reg(DMACON, 0x0001); a.idle(1000);
        a.reg(INTREQ, 0x0080);
        a.until([&] { return a.t->dbg_hpos == 100; }, 300);       // the first word is half a line away
        a.reg(DMACON, 0x8201); a.idle(8);
        const bool at_once = a.reg(INTREQR) & 0x80;
        CHECK(at_once == (words == 1), "blocks of %d words: %s interrupt as DMA starts", words, at_once ? "an" : "no");
        a.reg(INTREQ, 0x0080); a.idle(227);
        CHECK(a.reg(INTREQR) & 0x80, "blocks of %d words: no interrupt for the first word", words);
        a.reg(DMACON, 0x0001); a.idle(1000);
    }
}

// Disk: read a track through the drive, check it, write another and look at the image. ------------------
static void motor_on(Amiga &a) {
    a.wb(B8520 + PRB, 0xff); a.wb(B8520 + DDRB, 0xff);
    a.wb(B8520 + PRB, 0x7f); a.wb(B8520 + PRB, 0x77);              // motor on, then select DF0
}
static void seek(Amiga &a, int from, int to, int side) {
    uint8_t v = 0x77 & (side ? ~4 : ~0) & (to > from ? ~2 : ~0);
    a.wb(B8520 + PRB, v);
    for (int i = 0; i < abs(to - from); i++) { a.wb(B8520 + PRB, v & ~1); a.wb(B8520 + PRB, v); a.idle(3000); }
}
static bool transfer(Amiga &a, uint32_t at, int words, bool write) {
    a.reg(INTREQ, 0x0002); a.ptr(DSKPT, at); a.reg(DMACON, 0x8210);
    a.reg(DSKLEN, 0x4000);
    a.reg(DSKLEN, 0x8000 | write << 14 | words); a.reg(DSKLEN, 0x8000 | write << 14 | words);
    bool done = false;
    for (int i = 0; i < 4000 && !done; i++) { a.idle(400); done = a.reg(INTREQR) & 2; }
    a.reg(DSKLEN, 0x4000);
    return done;
}
static void disk() {
    Amiga a(ntsc);
    a.wb(A8520 + DDRA, 3); a.wb(A8520 + PRA, 2);
    Random r(seed);
    a.disk.resize(901120);
    for (auto &b : a.disk) b = r.next();
    // DF1: empty, with its ID on RDY while the motor is off, or not there.
    a.wb(B8520 + PRB, 0xff); a.wb(B8520 + DDRB, 0xff); a.wb(B8520 + PRB, 0xef);
    CHECK((a.rb(A8520) & 0x3c) == 0, "DF1 answers %02x", a.rb(A8520) & 0x3c);
    a.t->fd_second = 0; a.idle(10);
    CHECK((a.rb(A8520) & 0x3c) == 0x3c, "a missing DF1 answers %02x", a.rb(A8520) & 0x3c);
    motor_on(a);
    CHECK(!(a.rb(A8520) & 0x10), "the head is not on track 0");
    const int cylinder = 3, side = 1, track = cylinder * 2 + side;
    seek(a, 0, cylinder, side);
    CHECK(a.rb(A8520) & 0x10, "the head stayed on track 0");
    a.reg(ADKCON, 0x7fff); a.reg(ADKCON, 0x9500); a.reg(DSKSYNC, 0x4489);
    auto read_track = [&](const char *when) {
        const int words = 6334 + mfm::SECTOR_WORDS + 8;
        CHECK(transfer(a, 0x20000, words, false), "%s: no end of disk DMA", when);
        std::vector<uint16_t> buffer(a.ram() + 0x10000, a.ram() + 0x10000 + words), got;
        CHECK(buffer[0] == 0x4489, "%s: DMA starts with %04x", when, buffer[0]);
        CHECK(mfm::decode(buffer, track, got) == 11, "%s: not every sector is good", when);
        bool same = true;
        for (size_t i = 0; i < got.size(); i++) {
            const size_t at = track * 11 * 512 + 2 * i;
            same &= got[i] == (a.disk[at] << 8 | a.disk[at + 1]);
        }
        CHECK(same, "%s: the track is not the image's", when);
    };
    read_track("first read");
    // Write a whole new track: gap, sectors, gap.
    std::vector<uint16_t> fresh(11 * 256);
    for (auto &w : fresh) w = r.next();
    std::vector<uint16_t> out(200, 0xaaaa), body = mfm::encode(track, fresh);
    out.insert(out.end(), body.begin(), body.end()); out.resize(out.size() + 8, 0xaaaa);
    for (size_t i = 0; i < out.size(); i++) a.ram()[0x18000 + i] = out[i];
    const std::vector<uint8_t> before = a.disk;
    a.reg(ADKCON, 0x0400);
    CHECK(transfer(a, 0x30000, out.size(), true), "no end of the write");
    a.reg(ADKCON, 0x8400); a.idle(2000);
    size_t wrong = 0, stray = 0;
    for (size_t i = 0; i < a.disk.size(); i++) {
        const size_t first = track * 11 * 512;
        if (i >= first && i < first + 11 * 512) {
            const uint16_t w = fresh[(i - first) / 2];
            wrong += a.disk[i] != ((i & 1) ? w & 255 : w >> 8);
        } else stray += a.disk[i] != before[i];
    }
    CHECK(!wrong && !stray, "after the write %zu bytes of the track are wrong and %zu others changed", wrong, stray);
    read_track("read back");
    // A protected disk keeps its contents.
    a.t->fd_protect = 1; a.idle(10);
    CHECK(!(a.rb(A8520) & 8), "no write protection");
    const std::vector<uint8_t> kept = a.disk;
    for (size_t i = 200; i < out.size(); i++) a.ram()[0x18000 + i] ^= 0x5555;
    transfer(a, 0x30000, 1500, true);
    CHECK(kept == a.disk, "a protected disk changed");
}

// The same through an image of raw tracks: Paula reads a track that is longer than usual, starts
// anywhere and has faster and slower sectors, and nobody can write to it. ------------------------------
static void rawdisk() {
    Amiga a(ntsc);
    a.wb(A8520 + DDRA, 3); a.wb(A8520 + PRA, 2);
    Random r(seed);
    const int cylinder = seed % 2 ? 83 : 2, side = 1, track = cylinder * 2 + side;
    std::vector<uint16_t> data(11 * 256);
    for (auto &w : data) w = r.next();
    std::vector<uint16_t> words = mfm::encode(track, data);
    const int length = r.next() % 2 ? 105514 : 99888, turn = r.next() % length, beats = (length + 111) / 112;
    std::vector<int> cells(length);
    for (int i = 0; i < length; i++) {
        const size_t word = i / 16;
        const int v = word < words.size() ? words[word] >> (15 - i % 16) & 1 : !(i & 1);
        cells[(i + turn) % length] = v;
    }
    // An ADF is written and goes out first: the drive's last access was a write.
    a.disk.assign(901120, 0);
    motor_on(a);
    seek(a, 0, 2, side);
    a.reg(ADKCON, 0x7fff); a.reg(ADKCON, 0x9500); a.reg(DSKSYNC, 0x4489);
    for (size_t i = 0; i < words.size(); i++) a.ram()[0x18000 + i] = words[i];
    a.reg(ADKCON, 0x0400);
    CHECK(transfer(a, 0x30000, words.size(), true), "no end of the ADF's write");
    a.reg(ADKCON, 0x8400); a.idle(2000);
    CHECK(std::any_of(a.disk.begin(), a.disk.end(), [](uint8_t b) { return b; }), "the ADF is not written");
    a.disk.clear(); a.idle(2000);
    a.disk.assign(Amiga::RAW_TRACKS, 0);
    uint8_t *slot = &a.disk[track * 16384];
    const auto put = [&](int word, int v) { slot[2 * word] = v >> 8; slot[2 * word + 1] = v; };
    put(2, beats); put(3, length - 112 * (beats - 1));
    // A tenth of the disk 5 % slower, another one 5 % faster, as protected sectors are. They are
    // apart: from one to the other at once is more than Paula's data separator follows.
    double at = 0;
    int before = 0;
    for (int b = 0; b < beats; b++) {
        const double nominal = 5675264.0 * (b == beats - 1 ? length - 112 * b : 112) / length;
        at += nominal * (b * 10 / beats == 3 ? 1.05 : b * 10 / beats == 6 ? 0.95 : 1.0);
        const int end = b == beats - 1 ? 5675264 : int(at);
        put(8 * (b + 1) + 7, end - before); before = end;
    }
    for (int i = 0; i < length; i++)
        if (cells[i]) slot[16 * (i / 112 + 1) + i % 112 / 8] |= 0x80 >> i % 8;
    const std::vector<uint8_t> image = a.disk;
    seek(a, 2, seed % 2 ? 85 : 2, side);                              // the head stops at the last cylinder
    CHECK(!(a.rb(A8520) & 8), "raw tracks are not write-protected");
    const int count = 7200;                                          // a turn and a sector more
    CHECK(transfer(a, 0x20000, count, false), "no end of disk DMA");
    std::vector<uint16_t> buffer(a.ram() + 0x10000, a.ram() + 0x10000 + count), got;
    CHECK(mfm::decode(buffer, track, got) == 11 && got == data, "a track of %d cells from cell %d is not read right", length, turn);
    CHECK(transfer(a, 0x30000, 1500, true), "no end of the write");
    a.idle(2000);
    CHECK(a.disk == image, "raw tracks changed");
    // The index comes once in a turn.
    a.rb(B8520 + ICR);
    const auto &hole_n = a.t->rootp->a500_sim_top__DOT__machine__DOT__d_index_n;
    const auto index = [&] {
        a.until([&] { return !(hole_n & 1); }, 800000);
        a.until([&] { return bool(hole_n & 1); }, 800000);
    };
    index(); const uint64_t from = a.clocks; index();
    CHECK(a.clocks - from == 5675264, "a turn takes %d clocks", int(a.clocks - from));
}

// The head changes sides at every point of a sector's start, and a read begins at once, as
// loaders do that don't wait. The first sector that follows a sync word has to be whole. ------------------
static void headchange() {
    Amiga a(ntsc);
    a.wb(A8520 + DDRA, 3); a.wb(A8520 + PRA, 2);
    Random r(seed);
    a.disk.resize(901120);
    for (auto &b : a.disk) b = r.next();
    motor_on(a);
    seek(a, 0, 1, 0);
    a.reg(ADKCON, 0x7fff); a.reg(ADKCON, 0x9500); a.reg(DSKSYNC, 0x4489);
    const auto &off = a.t->rootp->a500_sim_top__DOT__machine__DOT__df__BRA__0__KET____DOT__drive__DOT__off;
    int side = 0;
    const int points[] = {542, 543, 0, 1, 2, 3, 4, 5, 6, 7, 8, 20, 27, 28, 29, 31, 32, 300};
    for (int at : points) {
        while (off == at) a.idle(8);
        while (off != at) a.idle(8);
        side ^= 1;
        a.wb(B8520 + PRB, 0x77 & (side ? ~4 : ~0));
        CHECK(transfer(a, 0x20000, mfm::SECTOR_WORDS + 16, false), "head change at word %d: no end of disk DMA", at);
        std::vector<uint16_t> buffer(1, 0x4489), got;                // the read can start after one or two sync words
        buffer.insert(buffer.end(), a.ram() + 0x10000, a.ram() + 0x10000 + mfm::SECTOR_WORDS + 16);
        size_t head = 0;
        while (buffer[head] == 0x4489) head++;
        const int s = (buffer[head + 1] & 0x5555) << 1 >> 8 | (buffer[head + 3] & 0x5555) >> 8, track = 2 + side;
        CHECK(mfm::decode(buffer, track, got) == 1, "head change at word %d: the first sector (%04x %04x %04x %04x) is not good",
              at, buffer[head], buffer[head + 1], buffer[head + 2], buffer[head + 3]);
        bool same = s < mfm::SECTORS;
        for (int i = 0; same && i < 256; i++) {
            const size_t from = (track * mfm::SECTORS + s) * 512 + 2 * i;
            same = got[s * 256 + i] == (a.disk[from] << 8 | a.disk[from + 1]);
        }
        CHECK(same, "head change at word %d: sector %d is not the image's", at, s);
    }
}

// Paula's side of the disk: its slots, how transfers end, and bytes read without DMA. -----------------------
static void diskport() {
    Amiga a(ntsc);
    a.wb(A8520 + DDRA, 3); a.wb(A8520 + PRA, 2);
    const auto &pin = a.t->rootp->a500_sim_top__DOT__machine__DOT__dsk_wd;
    const auto &gate = a.t->rootp->a500_sim_top__DOT__machine__DOT__dsk_wg;
    const auto &over = a.t->rootp->a500_sim_top__DOT__machine__DOT__paula_i__DOT__disk__DOT__int_blk;
    std::map<int, int> lines[2];                                  // a line's disk slots, as bits: how often
    int slots = 0, ones = 0, end_slot = 0;
    bool write = false;
    uint64_t end = 0;
    a.on_clock = [&] {
        const int h = a.t->dbg_hpos;
        if (a.t->phase == 4) {
            if (h == 0) { lines[write][slots]++; slots = 0; }
            if (a.t->dbg_owner == 2) slots |= 1 << h;
        }
        ones += pin && gate;
        if (over) { end_slot = h; end = a.cck(); }
    };
    static constexpr uint16_t NOTHING = 0xdead;                   // no word of a track looks like this
    auto read = [&](int words) {                                  // how many words come in
        for (int i = 0; i < words + 4; i++) a.ram()[0x10000 + i] = NOTHING;
        CHECK(transfer(a, 0x20000, words, false), "a read of %d words never ends", words);
        int n = 0;
        while (a.ram()[0x10000 + n] != NOTHING) n++;
        return n;
    };
    // Nothing arrives from a drive that is not selected: zeros, 112 slots for each word.
    a.reg(ADKCON, 0x7fff); a.reg(ADKCON, 0x9100);
    const uint64_t from = a.cck();
    const int silent = read(40);
    CHECK(silent >= 39 && silent <= 40, "%d of 40 words without a drive", silent);
    for (int i = 0; i < silent; i++)
        CHECK(a.ram()[0x10000 + i] == 0, "word %d without a drive is %04x", i, a.ram()[0x10000 + i]);
    CHECK(end - from > 39 * 112 && end - from < 40 * 112 + 250, "40 words take %d slots", int(end - from));
    // The gate closes on the last three bits of a write.
    for (int i = 0; i < 5; i++) a.ram()[0x18000 + i] = 0xffff;
    ones = 0; write = true;
    CHECK(transfer(a, 0x30000, 5, true), "a write of 5 words never ends");
    write = false;
    CHECK(ones == 5 * 16 - 3, "%d of 80 bits reach the drive", ones);
    // A read ends as its last word leaves for memory, in slot B. If no other word
    // was waiting when that one was complete, it ends right there, without it.
    Random r(seed);
    a.disk.resize(901120);
    for (auto &b : a.disk) b = r.next();
    motor_on(a);
    a.reg(ADKCON, 0x8400); a.reg(DSKSYNC, 0x4489);
    int whole = 0, cut = 0;
    for (int words = 2; words < 22; words++) {
        const int n = read(words);
        CHECK(n == words ? end_slot == 0x0b : n == words - 1, "read of %d words: %d come in, the end is in slot %02x",
              words, n, end_slot);
        (n == words ? whole : cut)++;
    }
    CHECK(whole && cut, "%d reads are complete, %d lack a word", whole, cut);
    // Words that wait for memory take the last of the three slots.
    read(600);
    for (auto &l : lines[0]) CHECK(!l.first || l.first == 0x800 || l.first == 0xa00 || l.first == 0xa80,
                                   "%d lines of a read have the slots %04x", l.second, l.first);
    CHECK(lines[0][0x800] && lines[0][0xa00] && lines[0][0xa80], "lines with one, two, three words read: %d, %d, %d",
          lines[0][0x800], lines[0][0xa00], lines[0][0xa80]);
    // DSKBYTR gives the bytes to the processor. WORDSYNC lines them up without DMA too.
    std::vector<uint8_t> bytes;
    for (int i = 0; i < 100000 && bytes.size() < 3200; i++) {
        const uint16_t v = a.reg(DSKBYTR);
        if (v & 0x8000) bytes.push_back(v);
    }
    int good = 0;
    for (int odd = 0; odd < 2; odd++) {
        std::vector<uint16_t> words, got;
        for (size_t i = odd; i + 1 < bytes.size(); i += 2) words.push_back(bytes[i] << 8 | bytes[i + 1]);
        mfm::decode(words, 0, got);
        for (int s = 0; s < 11; s++) {
            bool same = true;
            for (int i = s * 256; i < s * 256 + 256; i++) same &= got[i] == (a.disk[2 * i] << 8 | a.disk[2 * i + 1]);
            good += same;
        }
    }
    CHECK(good >= 1, "%zu bytes by hand, without a good sector", bytes.size());
}

// Keyboard: power-up codes, keys, and what it does without an answer. ---------------------------------------
static void key_answer(Amiga &a) { a.wb(A8520 + CRA, 0x40); a.idle(400); a.wb(A8520 + CRA, 0); }
static int key_byte(Amiga &a, int colour_clocks, bool answer) {   // the byte, or -1
    for (int i = 0; i < colour_clocks / 200; i++) {
        a.idle(200);
        if (a.rb(A8520 + ICR) & 8) {
            const uint8_t v = ~a.rb(A8520 + SDR);
            if (answer) key_answer(a);
            return uint8_t(v >> 1 | v << 7);
        }
    }
    return -1;
}
static void press(Amiga &a, int code, bool up) {
    a.t->key_valid = 1; a.t->key_code = code; a.t->key_up = up; a.step(); a.t->key_valid = 0;
}
static void keyboard() {
    Amiga a(ntsc);
    a.wb(A8520 + ICR, 0x7f); a.wb(A8520 + CRA, 0);
    // The keyboard first clocks single bits until it is answered. Without an answer to
    // a byte it does so again, says that it was out of step with F9 and repeats the byte.
    const auto in_step = [&] { a.idle(530000); key_answer(a); a.rb(A8520 + ICR); };
    in_step();
    const int first = key_byte(a, 600000, false);
    in_step();
    const int lost = key_byte(a, 600000, true), again = key_byte(a, 100000, true), second = key_byte(a, 100000, true);
    CHECK(first == 0xfd && lost == 0xf9 && again == 0xfd && second == 0xfe, "power-up codes %02x %02x %02x %02x",
          first, lost, again, second);
    press(a, 0x45, false);
    CHECK(key_byte(a, 100000, true) == 0x45, "Esc down");
    press(a, 0x45, true); press(a, 0x20, false); press(a, 0x20, true);
    CHECK(key_byte(a, 100000, true) == 0xc5, "Esc up");
    CHECK(key_byte(a, 100000, true) == 0x20, "A down");
    CHECK(key_byte(a, 100000, true) == 0xa0, "A up");
    press(a, 0x62, false); press(a, 0x62, true); press(a, 0x62, false);
    CHECK(key_byte(a, 100000, true) == 0x62 && key_byte(a, 100000, true) == 0xe2, "Caps Lock sends one code per press");
    CHECK(key_byte(a, 100000, true) == -1, "a code too many");
    // The same with keys, and this time the F9 gets no answer either.
    press(a, 0x33, false); press(a, 0x33, true);
    CHECK(key_byte(a, 100000, false) == 0x33, "C down");
    in_step();
    CHECK(key_byte(a, 600000, false) == 0xf9, "out of step");
    in_step();
    const int still = key_byte(a, 600000, true), down = key_byte(a, 100000, true), up = key_byte(a, 100000, true);
    CHECK(still == 0xf9 && down == 0x33 && up == 0xb3, "after the gap %02x %02x %02x", still, down, up);
}

// Serial port: both word lengths, flags, overrun and bit times. ------------------------------------------------
static void serial() {
    Amiga a(ntsc);
    a.serial_delay = 40;
    for (const int setup : {19, 371, 0x8000 | 60}) {
        const int bits = setup & 0x8000 ? 9 : 8, bit = (setup & 0x7fff) + 1, frame = bit * (bits + 2);
        a.reg(SERPER, setup); a.reg(INTREQ, 0x0801); a.idle(4 * frame);
        a.reg(INTREQ, 0x0801);
        CHECK((a.reg(SERDATR) & 0x7000) == 0x3000, "idle port reads %04x", a.reg(SERDATR));
        for (int v : {0x155, 0x0a3, 0x100, 0x0ff, 0x001}) {
            v &= (1 << bits) - 1;
            a.reg(SERDAT, 1 << bits | v);
            const uint64_t from = a.cck();
            CHECK(a.until([&] { return !a.t->ser_txd; }, 4 * bit), "no start bit");
            const uint64_t start = a.clocks;
            for (int i = 0; i < 1000 && !(a.reg(INTREQR) & 0x800); i++) a.idle(bit / 4);
            const int took = a.cck() - from;
            CHECK(took > bit * bits && took < bit * (bits + 4), "%d bits of %d take %d", bits, bit, took);
            const uint16_t got = a.reg(SERDATR);
            CHECK((got & 0x5fff & ((2 << bits) - 1)) == (1 << bits | v) && (got & 0x4000) && !(got & 0x8000),
                  "sent %03x, SERDATR is %04x", v, got);
            a.reg(INTREQ, 0x0801);
            a.until([&] { return a.clocks >= start + uint64_t(bit) * (bits + 3) * 8; }, frame * 2);
        }
        // Two words without a read in between: overrun.
        for (int i = 0; i < 2; i++) {
            a.reg(SERDAT, 1 << bits | 0x2a);
            a.idle(frame + 2 * bit + 20);
        }
        CHECK(a.reg(SERDATR) & 0x8000, "no overrun");
        a.reg(INTREQ, 0x0801);
        CHECK(!(a.reg(SERDATR) & 0xc000), "flags stay after the interrupt is cleared");
    }
    // Break: the line stays low.
    a.reg(ADKCON, 0x8800); a.idle(10);
    CHECK(!a.t->ser_txd, "no break"); a.reg(ADKCON, 0x0800); a.idle(10); CHECK(a.t->ser_txd, "break does not end");
}

// CIAs: ports, timers, event counters and the interrupt register. ----------------------------------------------------
static void cia() {
    Amiga a(ntsc);
    a.t->par_i = 0x5a;
    CHECK(a.rb(A8520 + PRB) == 0x5a, "parallel input");
    a.wb(A8520 + PRB, 0x96); a.wb(A8520 + DDRB, 0xf0); a.idle(4);
    CHECK(a.t->par_oe == 0xf0 && (a.t->par_o & 0xf0) == 0x90 && a.rb(A8520 + PRB) == 0x9a, "mixed port");
    a.wb(A8520 + DDRB, 0);
    for (const uint32_t c : {A8520, B8520}) {
        auto ticks = [&] { return a.cck() / 5; };                 // E cycles
        a.wb(c + ICR, 0x7f); a.rb(c + ICR); a.wb(c + CRA, 0); a.wb(c + CRB, 0);
        // One shot: latch + 1 cycles, then stopped and full again.
        for (const int latch : {40, 300, 1000}) {
            a.wb(c + CRA, 8); a.wb(c + TALO, latch); a.wb(c + TAHI, latch >> 8);
            const uint64_t from = ticks();
            for (int i = 0; i < 3000 && !(a.rb(c + ICR) & 1); i++) {}
            const int took = ticks() - from;
            CHECK(took >= latch && took <= latch + 6, "one shot of %d takes %d", latch, took);
            CHECK(!(a.rb(c + CRA) & 1) && a.rb(c + TALO) == (latch & 255) && a.rb(c + TAHI) == latch >> 8, "after one shot");
        }
        // Continuous: the period is latch + 1.
        a.wb(c + CRA, 0); a.wb(c + TALO, 99); a.wb(c + TAHI, 0); a.rb(c + ICR); a.wb(c + CRA, 0x11);
        const uint64_t from = ticks();
        int hits = 0;
        while (ticks() - from < 1000) hits += a.rb(c + ICR) & 1;
        CHECK(hits == 9 || hits == 10, "%d underflows of 100 in 1000", hits);
        // Timer B counts timer A's underflows.
        a.wb(c + TBLO, 200); a.wb(c + TBHI, 0); a.wb(c + CRB, 0x51);
        const int b0 = a.rb(c + TBLO);
        a.idle(5 * 100 * 20);
        const int b1 = a.rb(c + TBLO);
        CHECK(b0 - b1 >= 20 && b0 - b1 <= 21, "20 underflows counted as %d", b0 - b1);
        a.wb(c + CRA, 0); a.wb(c + CRB, 0);
        // Interrupts: only through the mask, and a read clears them.
        const int level = c == A8520 ? 0x0008 : 0x2000;
        a.reg(INTREQ, 0x7fff); a.wb(c + TALO, 10); a.wb(c + TAHI, 0); a.wb(c + CRA, 0x19); a.idle(200);
        CHECK(!(a.reg(INTREQR) & level), "interrupt without a mask");
        a.wb(c + ICR, 0x81); a.idle(20);
        CHECK(a.reg(INTREQR) & level, "no interrupt when the mask opens");
        CHECK((a.rb(c + ICR) & 0x81) == 0x81 && a.rb(c + ICR) == 0, "ICR keeps its flags");
        a.reg(INTREQ, level); a.idle(4);
        CHECK(!(a.reg(INTREQR) & level), "interrupt comes back");
        a.wb(c + ICR, 0x7f);
    }
    // Event counters: CIA B counts lines, CIA A frames; reading the high byte
    // freezes the value until the low byte is read.
    a.wb(B8520 + TODHI, 0); a.wb(B8520 + TODMID, 0x0f); a.wb(B8520 + TODLO, 0xf0);
    a.idle(227 * 100);
    const int hi = a.rb(B8520 + TODHI), mid = a.rb(B8520 + TODMID);
    a.idle(227 * 200);
    CHECK(a.rb(B8520 + TODMID) == mid, "the counter is not frozen");
    const int lines = (hi << 16 | mid << 8 | a.rb(B8520 + TODLO)) - 0xff0;
    CHECK(lines >= 99 && lines <= 101, "100 lines counted as %d", lines);
    a.wb(A8520 + TODHI, 0); a.wb(A8520 + TODMID, 0); a.wb(A8520 + TODLO, 0);
    a.rb(A8520 + ICR); a.wb(A8520 + CRB, 0x80); a.wb(A8520 + TODHI, 0); a.wb(A8520 + TODMID, 0); a.wb(A8520 + TODLO, 2);
    a.wb(A8520 + CRB, 0);
    a.next_frame(); a.next_frame(); a.idle(4000);
    CHECK(a.rb(A8520 + TODLO) == 2 && (a.rb(A8520 + ICR) & 4), "two frames: counter %d, no alarm", a.rb(A8520 + TODLO));
}

// Interrupt levels, controllers and the mouse. ---------------------------------------------------------------------------
static void inputs() {
    Amiga a(ntsc);
    a.wb(A8520 + ICR, 0x7f); a.wb(B8520 + ICR, 0x7f); a.reg(DMACON, 0x7fff);
    static const int levels[14] = {1, 1, 1, 2, 3, 3, 3, 4, 4, 4, 4, 5, 5, 6};
    for (int i = 0; i < 14; i++) {
        a.reg(INTENA, 0x7fff); a.reg(INTREQ, 0x7fff); a.idle(8);
        CHECK(a.t->o_ipl_n == 7, "IPL with nothing pending");
        a.reg(INTREQ, 0x8000 | 1 << i); a.reg(INTENA, 0x8000 | 1 << i); a.idle(8);
        CHECK(a.t->o_ipl_n == 7, "IPL without the master bit");
        a.reg(INTENA, 0xc000); a.idle(8);
        CHECK((~a.t->o_ipl_n & 7) == levels[i], "source %d has level %d", i, ~a.t->o_ipl_n & 7);
    }
    a.reg(INTENA, 0x7fff); a.reg(INTREQ, 0x7fff);
    a.next_frame(); a.idle(300);
    CHECK(a.reg(INTREQR) & 0x20, "no vertical blank interrupt");
    // A mouse turned both ways, in steps of a quarter period.
    static const int quad[4] = {0, 1, 3, 2};
    int pos_x = 0, pos_y = 0;
    auto mouse = [&] { a.t->joy0_n = quad[pos_y & 3] % 2 << 0 | quad[pos_x & 3] % 2 << 1 | quad[pos_y & 3] / 2 << 2 | quad[pos_x & 3] / 2 << 3; a.idle(300); };
    mouse();
    a.reg(JOYTEST, 0);
    const uint16_t m0 = a.reg(JOY0DAT);
    for (int i = 0; i < 25; i++) { pos_x++; if (i % 5 == 0) pos_y--; mouse(); }
    const uint16_t m1 = a.reg(JOY0DAT);
    const int dx = int8_t(m1 - m0), dy = int8_t((m1 >> 8) - (m0 >> 8));
    CHECK(abs(dx) == 25 && abs(dy) == 5, "mouse moved %d,%d", dx, dy);
    // Joystick: right, left, down, up in the usual decoding.
    for (int i = 0; i < 4; i++) {
        a.t->joy1_n = 0xf & ~(1 << (3 - i)); a.idle(300);
        const uint16_t j = a.reg(JOY1DAT);
        const int right = j >> 1 & 1, left = j >> 9 & 1, down = (j >> 1 ^ j) & 1, up = (j >> 9 ^ j >> 8) & 1;
        CHECK((right << 3 | left << 2 | down << 1 | up) == 1 << (3 - i), "joystick direction %d reads %04x", i, j);
    }
    a.t->joy1_n = 0xf; a.t->fire0_n = 2; a.t->fire1_n = 1; a.reg(POTGO, 0xff00); a.idle(300);
    CHECK((a.rb(A8520) & 0xc0) == 0x80, "first buttons read %02x", a.rb(A8520));
    CHECK((a.reg(POTGOR) & 0x5500) == 0x1500, "second buttons read %04x", a.reg(POTGOR));
}

// What is left of the bus for the processor. ------------------------------------------------------------------------------
static void contention() {
    Amiga a(ntsc);
    a.wb(A8520 + DDRA, 3); a.wb(A8520 + PRA, 2);
    auto reads = [&](int planes, bool hires, uint16_t dma) {       // chip RAM reads in 20 lines
        a.reg(BPLCON0, hires << 15 | planes << 12 | 0x200); a.reg(DIWSTRT, 0x2c81); a.reg(DIWSTOP, 0xf4c1);
        a.reg(DDFSTRT, hires ? 0x3c : 0x38); a.reg(DDFSTOP, hires ? 0xd4 : 0xd0);
        a.reg(DMACON, 0x07ff); a.reg(DMACON, 0x8200 | dma);
        a.next_frame();
        a.until([&] { return a.t->video_y == 100 && a.t->video_x < 4; }, 80000);
        const uint64_t end = a.cck() + 20 * 227; int n = 0;
        while (a.cck() < end) { a.rd(0x1000 + 2 * n); n++; }
        return n;
    };
    // Every second slot is the processor's; refresh takes none of its turns.
    const int alone = reads(0, false, 0), four = reads(4, false, 0x100), six = reads(6, false, 0x100);
    const int hires4 = reads(4, true, 0x100), hires2 = reads(2, true, 0x100);
    CHECK(alone >= 2230 && alone <= 2270, "alone: %d reads", alone);
    CHECK(four >= alone - 25, "four lores planes cost %d reads", alone - four);
    CHECK(alone - six >= 20 * 38 && alone - six <= 20 * 42, "six lores planes cost %d reads", alone - six);
    CHECK(alone - hires2 <= 25, "two hires planes cost %d reads", alone - hires2);
    CHECK(alone - hires4 >= 20 * 78 && alone - hires4 <= 20 * 84, "four hires planes cost %d reads", alone - hires4);

    // The Copper switches sprite DMA off next to sprite 0's slots, 15 and 17
    // hex. The switch works three slots after the write, and there the sprite
    // still keeps its slot, but fetches nothing.
    enum { FREE = 0, SPR = 5, CPU = 8, BLOCK = 9 };                 // the owners of agnus.sv
    std::vector<int> owners(Amiga::HEIGHT * 256);
    a.on_clock = [&] { if (a.t->phase == 5) owners[a.t->video_y * 256 + a.t->dbg_hpos] = a.t->dbg_owner; };
    std::vector<uint16_t> list = {SPR0PT, 0, SPR0PT + 2, 0x4000};
    for (int i = 0; i < 5; i++)
        for (uint16_t w : {(80 + 2 * i) << 8 | 0x0f + 2 * i, 0xfffe, +DMACON, 0x0020, (80 + 2 * i) << 8 | 0xc1, 0xfffe, +DMACON, 0x8020})
            list.push_back(w);
    list.push_back(0xffff); list.push_back(0xfffe);
    for (size_t i = 0; i < list.size(); i++) a.ram()[0x1000 + i] = list[i];
    a.ram()[0x2000] = 60 << 8 | 0x80; a.ram()[0x2001] = 200 << 8;   // lines 60 to 199
    for (int i = 1; i < 8; i++) a.ptr(SPR0PT + 4 * i, 0x6000);      // zeros: never switched on
    a.reg(DMACON, 0x07ff); a.ptr(COP1LC, 0x2000); a.reg(DMACON, 0x82a0);
    a.next_frame(); a.next_frame(); a.next_frame();
    static const int expected[5][2] = {{FREE, FREE}, {BLOCK, FREE}, {SPR, BLOCK}, {SPR, SPR}, {SPR, SPR}};
    for (int i = 0; i < 5; i++) {
        const int *off = &owners[(80 + 2 * i) * 256], *on = off + 256;
        CHECK(off[0x15] == expected[i][0] && off[0x17] == expected[i][1] && on[0x15] == SPR && on[0x17] == SPR,
              "sprite DMA off in slot %x: slots 15 and 17 went to %d and %d, and to %d and %d a line later",
              0x10 + 2 * i, off[0x15], off[0x17], on[0x15], on[0x17]);
    }

    // The write half of TAS has the slot three after its read, or none if that
    // one is taken. TAS never takes longer.
    reads(6, false, 0x100);
    int landed = 0, lost = 0, wrong = 0, late = 0; uint64_t start = 0, read_at = 0; bool written = false;
    a.on_clock = [&] {
        if (a.t->phase != 5 || a.t->dbg_owner != CPU || a.clocks < start) return;
        if (!read_at) read_at = a.cck(); else written = a.cck() == read_at + 3;
    };
    for (int i = 0; i < 3000; i++) {
        a.wr(0x3000, 0x1234); start = a.clocks; read_at = 0; written = false;
        const bool odd = i & 1; const uint8_t got = a.tas(0x3000 + odd);
        late += a.cck() > read_at + 4;
        const uint16_t now = a.ram()[0x1800], want = !written ? 0x1234 : odd ? 0x12b4 : 0x9234;
        wrong += got != (odd ? 0x34 : 0x12) || now != want; (written ? landed : lost)++;
    }
    CHECK(!wrong && !late, "TAS: %d wrong, %d late", wrong, late);
    CHECK(landed > 1000 && lost > 100, "TAS: %d writes landed, %d were lost", landed, lost);
}

// What ECS chips add. Runs with --ecs only. ---------------------------------------------------------------------------------
enum { BLTCON0L = 0x05a, BLTSIZV = 0x05c, BLTSIZH = 0x05e, DENISEID = 0x07c, BPLCON3 = 0x106, HTOTAL = 0x1c0, HSSTOP = 0x1c2,
       HBSTRT = 0x1c4, HBSTOP = 0x1c6, VTOTAL = 0x1c8, VSSTOP = 0x1ca, VBSTRT = 0x1cc, VBSTOP = 0x1ce, BEAMCON0 = 0x1dc,
       HSSTRT = 0x1de, VSSTRT = 0x1e0, DIWHIGH = 0x1e4 };
static void ecs_chips() {
    Amiga::agnus = Amiga::denise = 1; Amiga::chip_mask = 3;
    Amiga a(ntsc);
    Random r(seed);
    a.wb(A8520 + DDRA, 3); a.wb(A8520 + PRA, 2);
    CHECK((a.reg(DENISEID) & 0xff) == 0xfc, "Denise says %04x", a.reg(DENISEID));

    // 2 MiB of chip RAM, for the processor and for the blitter.
    for (uint32_t at = 0x1234; at < 0x200000; at += 0x80000) a.wr(at, at >> 8);
    for (uint32_t at = 0x1234; at < 0x200000; at += 0x80000) CHECK(a.rd(at) == uint16_t(at >> 8), "chip RAM at %06x", at);
    std::vector<uint16_t> m(1 << 20);
    for (size_t i = 0; i < m.size(); i++) a.ram()[i] = m[i] = r.next();
    a.reg(DMACON, 0x8640);
    auto same = [&](const char *what) {
        size_t i = 0;
        while (i < m.size() && a.ram()[i] == m[i]) i++;
        CHECK(i == m.size(), "%s: %06zx is %04x, not %04x", what, 2 * i, a.ram()[i], m[i]);
    };
    // Blits larger than BLTSIZE can say, across the 1 MiB line, and BLTCON0L.
    static const int sizes[][2] = {{100, 40}, {3, 1200}, {2047, 2}, {64, 1}, {1, 1024}};
    for (auto &size : sizes) {
        Blit b;
        b.con0 = 0x0f00 | (r.next() & 0xf000); b.con1 = r.next() & 0xf000; b.w = size[0]; b.h = size[1];
        b.pt[0] = 0x0fe000; b.pt[1] = 0x1e0000; b.pt[2] = 0x020000; b.pt[3] = 0x0ff000;
        a.reg(BLTCON0, b.con0); a.reg(BLTCON1, b.con1); a.reg(BLTAFWM, 0xffff); a.reg(BLTALWM, 0xffff);
        const int pt[4] = {BLTAPT, BLTBPT, BLTCPT, BLTDPT}, mod[4] = {BLTAMOD, BLTBMOD, BLTCMOD, BLTDMOD};
        for (int ch = 0; ch < 4; ch++) { a.ptr(pt[ch], b.pt[ch]); a.reg(mod[ch], b.mod[ch]); }
        const uint8_t minterm = r.next();
        a.wb(Amiga::CUSTOM + BLTCON0L + 1, minterm); b.con0 |= minterm;
        a.reg(BLTSIZV, b.h); a.reg(BLTSIZH, b.w);
        CHECK(blit_done(a), "blit of %d by %d never ends", b.w, b.h);
        b.run(m);
        same("large blit");
    }
    a.reg(DMACON, 0x0400);

    // BEAMCON0: between PAL and NTSC, and a line and frame of one's own.
    auto period = [&](auto pin, uint64_t limit) {
        auto fall = [&] { bool was = pin(); return a.until([&] { const bool now = pin(), f = was && !now; was = now; return f; }, limit); };
        if (!fall()) return -1;
        const uint64_t from = a.cck();
        return fall() ? int(a.cck() - from) : -1;
    };
    auto vs = [&] { return bool(a.t->vsync_n); };
    auto hs = [&] { return bool(a.t->hsync_n); };
    a.reg(BEAMCON0, 0x0020); a.next_frame(); a.next_frame();
    int got = period(vs, 200000);
    CHECK(got == 313 * 227, "a PAL frame takes %d", got);
    a.reg(BEAMCON0, 0x0000); a.next_frame(); a.next_frame();
    got = period(vs, 200000);
    CHECK(got == 263 * 455 / 2 || got == 263 * 455 / 2 + 1, "an NTSC frame takes %d", got);
    a.reg(BEAMCON0, 0x0800); a.next_frame(); a.next_frame();        // LOLDIS
    got = period(vs, 200000);
    CHECK(got == 263 * 227, "an NTSC frame of short lines takes %d", got);
    a.reg(HTOTAL, 113); a.reg(HSSTRT, 8); a.reg(HSSTOP, 16); a.reg(HBSTRT, 4); a.reg(HBSTOP, 24);
    a.reg(VTOTAL, 524); a.reg(VSSTRT, 5); a.reg(VSSTOP, 8); a.reg(VBSTRT, 0); a.reg(VBSTOP, 29);
    a.reg(BEAMCON0, 0x1b80);                                        // VARVBEN, LOLDIS, VARVSYEN, VARHSYEN, VARBEAMEN
    a.next_frame(); a.next_frame();
    got = period(hs, 2000);
    CHECK(got == 114, "a line of 114 takes %d", got);
    got = period(vs, 200000);
    CHECK(got == 525 * 114, "a frame of 525 such lines takes %d", got);
    a.until([&] { return a.t->video_y == 100; }, 100000);
    a.until([&] { return !a.t->hsync_n; }, 1000);
    const uint64_t from = a.cck();
    a.until([&] { return a.t->hsync_n; }, 1000);
    CHECK(a.cck() - from == 8, "hsync lasts %d", int(a.cck() - from));
    a.until([&] { return a.t->video_y == 520; }, 100000);
    const uint16_t high = a.reg(VPOSR);
    CHECK((high & 7) == 2, "line 520 has V10-V8 %d", high & 7);
    a.reg(BEAMCON0, ntsc ? 0x0000 : 0x0020);

    // One bitplane of ones in a window whose lines need DIWHIGH, with a black border.
    const int top = ntsc ? 0x40 : 0x108;
    std::fill(a.ram(), a.ram() + 0x20000, 0xffff);
    const uint16_t window[] = {
        BPL1PT, 0, BPL1PT + 2, 0x8000, BPL1MOD, 0xffd8, BPLCON0, 0x1201, BPLCON1, 0, BPLCON2, 0, BPLCON3, 0x0020,
        COLOR, 0x0f0, COLOR + 2, 0xf00, DDFSTRT, 0x38, DDFSTOP, 0xd0, DIWSTRT, uint16_t((top & 255) << 8 | 0x91),
        DIWSTOP, uint16_t((top + 8 & 255) << 8 | 0x31), DIWHIGH, uint16_t(0x2000 | (top + 8 >> 8) << 8 | top >> 8), 0xffff, 0xfffe};
    auto copper_list = [&](const uint16_t *list, size_t words) {
        for (size_t i = 0; i < words; i++) a.ram()[0x1000 + i] = list[i];
        a.reg(DMACON, 0x7fff); a.ptr(COP1LC, 0x2000); a.reg(COPJMP1, 0); a.reg(DMACON, 0x8380);
        a.next_frame(); a.next_frame(); a.next_frame();
    };
    copper_list(window, sizeof window / 2);
    int lines = 0, first = -1, green = 0, left = -1, wide = 0;
    for (int y = 0x20; y < Amiga::HEIGHT - 8; y++) {
        const uint16_t *line = &a.last_frame[y * Amiga::WIDTH];
        if (line[500] == 0xf00) { if (first < 0) first = y; lines++; }
        for (int x = 200; x < 900; x++) green += line[x] == 0x0f0;
        if (y == top) for (int x = 200; x < 900; x++) if (line[x] == 0xf00) { if (left < 0) left = x; wide++; }
    }
    // DIWSTOP's own H8 is 1, DIWHIGH says so too here. Position X is pixel 2X + 4.
    CHECK(first == top && lines == 8, "DIWHIGH opens %d lines from %03x", lines, first);
    CHECK(left == 2 * 0x91 + 4 && wide == 2 * (0x131 - 0x91), "the window is %d wide from %d", wide, left);
    CHECK(green == 0, "BRDRBLNK leaves %d pixels", green);

    // Lines whose DDFSTRT and DDFSTOP are 0, as AROS has them above its screen, leave nothing behind: the first line
    // of the picture is as long as the others. Only its bits are 1 here.
    std::fill(a.ram() + 0x4000, a.ram() + 0x8000, 0);
    std::fill(a.ram() + 0x4000, a.ram() + 0x4014, 0xffff);
    const uint16_t empty[] = {
        DIWSTRT, 0x0181, DIWSTOP, 0x0281, DIWHIGH, 0, DDFSTRT, 0, DDFSTOP, 0, BPLCON0, 0x0201, BPLCON1, 0, BPLCON3, 0,
        BPL1MOD, 0, COLOR, 0, COLOR + 2, 0xf00, 0x5e19, 0xfffe, DIWSTRT, 0x6081, BPLCON0, 0x1201, DIWSTOP, 0xa0c1,
        DDFSTRT, 0x38, DDFSTOP, 0xd0, BPL1PT, 0, BPL1PT + 2, 0x8000, DIWHIGH, 0x2000, 0xffff, 0xfffe};
    copper_list(empty, sizeof empty / 2);
    for (int y = 0x60; y < 0x63; y++) {
        int ones = 0;
        for (int x = 0; x < Amiga::WIDTH; x++) ones += a.last_frame[y * Amiga::WIDTH + x] == 0xf00;
        CHECK(ones == (y == 0x60 ? 640 : 0), "after empty lines, line %02x shows %d pixels of the first", y, ones);
    }

    // KILLEHB: six planes of ones are colour 31, and not at half its brightness.
    uint16_t bright[] = {BPL1PT, 0, BPL1PT + 2, 0x8000, BPL1PT + 4, 0, BPL1PT + 6, 0x8000, BPL1PT + 8, 0, BPL1PT + 10, 0x8000,
        BPL1PT + 12, 0, BPL1PT + 14, 0x8000, BPL1PT + 16, 0, BPL1PT + 18, 0x8000, BPL1PT + 20, 0, BPL1PT + 22, 0x8000,
        BPL1MOD, 0xffd8, BPL2MOD, 0xffd8, BPLCON0, 0x6200, BPLCON2, 0x0200, BPLCON3, 0, COLOR + 62, 0x0ece, DIWSTRT, 0x2c81,
        DIWSTOP, 0xf4c1, 0x8001, 0xfffe, BPLCON2, 0, 0xffff, 0xfffe};
    copper_list(bright, sizeof bright / 2);
    CHECK(a.last_frame[0x70 * Amiga::WIDTH + 500] == 0xece, "KILLEHB gives %03x", a.last_frame[0x70 * Amiga::WIDTH + 500]);
    CHECK(a.last_frame[0x90 * Amiga::WIDTH + 500] == 0x767, "half brite gives %03x", a.last_frame[0x90 * Amiga::WIDTH + 500]);

    // Super high resolution: 35 ns pixels of four colours, with the colour table that graphics.library makes of them:
    // the register's number holds two pixels, and its bits the colours of both. So a pen P shows its upper two bits.
    // Sprites 0 to 3 get theirs in the same way.
    static const uint16_t pen[4] = {0xc48, 0x0c4, 0x84c, 0xc0c}, spr[4] = {0, 0xcc0, 0x088, 0x8c4};
    std::vector<uint16_t> list;
    for (int i = 0; i < 16; i++) {
        list.insert(list.end(), {uint16_t(COLOR + 2 * i), uint16_t(pen[i & 3] | pen[i >> 2] >> 2)});
        list.insert(list.end(), {uint16_t(COLOR + 32 + 2 * i), uint16_t(spr[i & 3] | spr[i >> 2] >> 2)});
    }
    const int row = 0x60, at = 0x90;                                // lores position of the sprite
    for (uint16_t w : std::initializer_list<uint16_t>{BPL1PT, 0, BPL1PT + 2, 0x8000, BPL1PT + 4, 0, BPL1PT + 6, 0x8100, BPL1MOD, 0xff60,
             BPL2MOD, 0xff60, BPLCON0, 0x2241, BPLCON1, 0, BPLCON2, 0x24, BPLCON3, 0, DDFSTRT, 0x38, DDFSTOP, 0xd0, DIWSTRT, 0x2c81, DIWSTOP,
             0xf4c1, row << 8 | 1, 0xfffe, SPR0PT + 0x20, at >> 1, SPR0PT + 0x22, 0x10, SPR0PT + 0x26, 0x3335, SPR0PT + 0x24, 0x5553,
             (row + 1) << 8 | 1, 0xfffe, SPR0PT + 0x22, 0, 0xffff, 0xfffe}) list.push_back(w);
    for (int i = 0; i < 0x80; i++) a.ram()[0x4000 + i] = r.next();
    for (int i = 0; i < 0x80; i++) a.ram()[0x4080 + i] = r.next();
    copper_list(list.data(), list.size());
    // The bench's picture has every second pixel only, the one of the odd phases, so watch one line clock by clock.
    std::vector<uint16_t> shown(2 * Amiga::WIDTH + 1);
    a.on_clock = [&] { if (a.t->video_y == row) shown.at(2 * a.t->video_x + (a.t->phase & 1)) = a.t->rgb; };
    a.next_frame();
    a.on_clock = nullptr;
    auto wanted = [&](int x) {                                      // 35 ns pixel, counted from lores position 0
        const int n = x - 4 * (2 * 0x38 + 5);         // four pixels of low resolution before high resolution's
        auto bits = [&](int plane) { return a.ram()[0x4000 + 0x80 * plane + n / 16] >> (15 - n % 16) & 1; };
        // The sprite starts one pixel after its position, and SHSH1 moves it by 70 ns.
        const int s = (x - 4 * (at + 1) - 2) >> 1;
        const int v = s >= 0 && s < 16 ? (0x5553 >> (15 - s) & 1) | (0x3335 >> (15 - s) & 1) << 1 : 0;
        const uint16_t c = v ? spr[v] : pen[bits(0) | bits(1) << 1];
        return uint16_t((c & 0xccc) | (c & 0xccc) >> 2);
    };
    int wrong = 0, where = 0;
    for (int x = 4 * 0x82; x < 4 * 0x1a0; x++) if (shown[x + 9] != wanted(x) && !wrong++) where = x;
    CHECK(!wrong, "super high resolution: %d pixels differ, first %d is %03x, not %03x", wrong, where, shown[where + 9], wanted(where));
}

// The A600's address decoding, Gayle's registers and the IDE port. ---------------------------------------------------------
static void gayle() {
    enum { STATUS = 0xda8000, CHANGE = 0xda9000, ENABLE = 0xdaa000, CARD = 0xdab000, ID = 0xde1000 };
    Amiga::agnus = Amiga::denise = 1; Amiga::chip_mask = 1; Amiga::gayle = true;
    Amiga a(ntsc);
    a.wb(A8520 + DDRA, 3); a.wb(A8520 + PRA, 2);

    // As Kickstart 2.05 looks for Gayle: the custom registers must not show through
    // at DE1000, and the ID starts with 1101.
    a.reg(INTENA, 0x7fff);
    a.wr(ID + INTENA, 0xbfff);
    CHECK(a.reg(INTENAR) == 0, "a custom register answers at DE109A");
    a.wr(0xc00000 + INTENA, 0xbfff);
    CHECK(a.reg(INTENAR) == 0, "a custom register answers at C0009A");
    for (int round = 0; round < 2; round++) {
        a.wb(ID, 0);
        int id = 0;
        for (int i = 0; i < 8; i++) id = id << 1 | a.rb(ID) >> 7;
        CHECK(id == 0xd0, "the ID is %02x", id);
        a.rb(ID);
    }
    // The CIAs are at BFxxxx only, and there is no slow RAM.
    a.wb(A8520 + DDRB, 0xff); a.wb(A8520 + PRB, 0x5a); a.wb(0xaf0000 | ((A8520 + PRB) & 0xffff), 0xa5);
    CHECK(a.rb(A8520 + PRB) == 0x5a, "a CIA answers at AFxxxx");
    a.wr(0xc01000, 0x1234); a.rd(0);
    CHECK(a.ram()[(2 << 19) + 0x800] == 0 && a.ram()[0x800] == 0, "something is at C01000");

    // The port: two blocks of eight registers, four bytes apart, sixteen bits wide.
    CHECK(a.rd(0xda201c) == 0x7fff, "an empty port reads %04x", a.rd(0xda201c));
    a.t->ide_drive = 1;
    for (int i = 0; i < 16; i++) a.wr(0xda2000 + (i & 8) * 0x200 + (i & 7) * 4, 0x1357 * (i + 1));
    for (int i = 0; i < 16; i++) {
        const uint16_t want = 0x1357 * (i + 1), v = a.rd(0xda0000 + (i & 8) * 0x200 + (i & 7) * 4);
        CHECK(v == want, "IDE register %d reads %04x, not %04x", i, v, want);
        CHECK(a.rb(0xda2000 + (i & 8) * 0x200 + (i & 7) * 4) == want >> 8, "IDE register %d as a byte", i);
    }

    // The interrupt: Gayle remembers it, and it goes out on level 2 when enabled.
    auto level2 = [&] { a.reg(INTREQ, 8); a.idle(20); return (a.reg(INTREQR) & 8) != 0; };
    a.wb(CHANGE, 0); a.wb(ENABLE, 0);
    a.t->ide_irq_i = 1; a.idle(4);
    CHECK(a.rb(STATUS) == 0x80 && a.rb(CHANGE) == 0x80, "a request shows as %02x %02x", a.rb(STATUS), a.rb(CHANGE));
    CHECK(!level2(), "an interrupt that is not enabled");
    a.wb(ENABLE, 0x80);
    CHECK(level2(), "no interrupt");
    a.t->ide_irq_i = 0; a.idle(4);
    CHECK(a.rb(STATUS) == 0 && a.rb(CHANGE) == 0x80 && level2(), "the interrupt goes with the request");
    a.wb(CHANGE, 0xff);
    CHECK(level2(), "writing a one clears it");
    a.wb(CHANGE, 0x7f);
    CHECK(a.rb(CHANGE) == 3 && !level2(), "writing a zero does not clear it");
    // Without a card its bits stay low; what is written to the others reads back.
    a.wb(STATUS, 0xff); a.wb(CARD, 0xa9);
    CHECK(a.rb(STATUS) == 3 && a.rb(CARD) == 0xa9 && a.rb(ENABLE) == 0x80, "registers %02x %02x %02x", a.rb(STATUS), a.rb(CARD), a.rb(ENABLE));
    a.reset();
    CHECK(!a.rb(STATUS) && !a.rb(CHANGE) && !a.rb(ENABLE) && !a.rb(CARD), "a reset leaves something");
}

int main(int argc, char **argv) {
    static const std::map<std::string, void (*)()> tests = {
        {"audio", audio}, {"beam", beam}, {"blitter", blitter}, {"cia", cia}, {"contention", contention}, {"copper", copper},
        {"disk", disk}, {"diskport", diskport}, {"display", display}, {"ecs", ecs_chips}, {"gayle", gayle},
        {"headchange", headchange}, {"rawdisk", rawdisk}, {"inputs", inputs}, {"keyboard", keyboard}, {"memory", memory}, {"modes", modes}, {"serial", serial}};
    std::vector<std::string> names;
    for (int i = 1; i < argc; i++) {
        const std::string s = argv[i];
        if (s == "--ntsc") ntsc = true;
        else if (s == "--ecs") ecs = true;
        else if (s == "--count" && i + 1 < argc) count = atoi(argv[++i]);
        else if (s == "--seed" && i + 1 < argc) seed = strtoul(argv[++i], nullptr, 0);
        else if (s == "--dump" && i + 1 < argc) dump = argv[++i];
        else if (tests.count(s)) names.push_back(s);
        else { fprintf(stderr, "unknown argument %s\n", s.c_str()); return 2; }
    }
    if (names.empty()) for (auto &t : tests) names.push_back(t.first);
    int bad = 0;
    for (auto &n : names) {
        checks = failures = 0;
        Amiga::agnus = Amiga::denise = ecs; Amiga::chip_mask = ecs ? 3 : 0; Amiga::gayle = false;
        tests.at(n)();
        printf("%-10s %s %s: %d checks, %d failed\n", n.c_str(), ecs ? "ECS" : "OCS", ntsc ? "NTSC" : "PAL", checks, failures);
        fflush(stdout);
        bad += failures != 0;
    }
    return bad != 0;
}
