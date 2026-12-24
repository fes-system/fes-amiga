// SPDX-License-Identifier: GPL-3.0-or-later
// Software models of what the Amiga's chips do, written from the Hardware
// Reference Manual and the AmigaDOS track format. The chip tests compare the
// RTL with them, so nothing here may be taken from the RTL.
#pragma once
#include <cstdint>
#include <cstdio>
#include <string>
#include <utility>
#include <vector>

class Random {
    uint32_t s_;
public:
    explicit Random(uint32_t seed) : s_(seed * 2654435761u + 12345) { for (int i = 0; i < 8; i++) next(); }
    uint16_t next() { s_ ^= s_ << 13; s_ ^= s_ >> 17; s_ ^= s_ << 5; return s_ >> 8; }
    int below(int n) { return next() % n; }
};

// Blitter. ---------------------------------------------------------------------------------
struct Blit {
    uint16_t con0 = 0, con1 = 0, afwm = 0xffff, alwm = 0xffff, adat = 0, bdat = 0, cdat = 0;
    uint32_t pt[4] = {0, 0, 0, 0};                       // A, B, C, D
    int mod[4] = {0, 0, 0, 0};
    int w = 1, h = 1;

    // The area blit in memory of 2^18 words. Returns whether every word was zero.
    bool run(std::vector<uint16_t> &m) const {
        const bool down = con1 & 2, use[4] = {bool(con0 & 0x800), bool(con0 & 0x400), bool(con0 & 0x200), bool(con0 & 0x100)};
        const int step = down ? -2 : 2, ash = con0 >> 12, bsh = con1 >> 12;
        uint32_t p[4] = {pt[0], pt[1], pt[2], pt[3]};
        auto at = [&](uint32_t a) -> uint16_t & { return m[a >> 1 & (m.size() - 1)]; };
        auto shift = [&](uint16_t before, uint16_t now, int n) -> uint16_t {
            return down ? (uint32_t(now) << 16 | before) >> (16 - n) : (uint32_t(before) << 16 | now) >> n;
        };
        uint16_t a = adat, b = bdat, c = cdat, a_before = 0, b_before = 0;
        const uint16_t b_fixed = shift(bdat, bdat, bsh);
        bool zero = true, waiting = false; uint32_t late_at = 0; uint16_t late = 0;
        for (int y = 0; y < h; y++) {
            bool carry = con1 & 4;
            for (int x = 0; x < w; x++) {
                if (use[0]) { a = at(p[0]); p[0] += step; }
                if (use[1]) { b = at(p[1]); p[1] += step; }
                if (use[2]) { c = at(p[2]); p[2] += step; }
                if (waiting) at(late_at) = late;             // the last result leaves after these reads
                const uint16_t masked = a & (x == 0 ? afwm : 0xffff) & (x == w - 1 ? alwm : 0xffff);
                const uint16_t as = shift(a_before, masked, ash), bs = use[1] ? shift(b_before, b, bsh) : b_fixed;
                a_before = masked; b_before = b;
                uint16_t d = 0;
                for (int i = 0; i < 8; i++)
                    if (con0 >> i & 1) d |= (i & 4 ? as : ~as) & (i & 2 ? bs : ~bs) & (i & 1 ? c : ~c);
                if (d) zero = false;
                if (con1 & 0x18) {
                    uint16_t out = 0;
                    for (int i = 0; i < 16; i++) {
                        const bool bit = d >> i & 1;
                        if (con1 & 0x10 ? bit != carry : bit || carry) out |= 1 << i;
                        carry ^= bit;
                    }
                    d = out;
                }
                if (use[3]) { late_at = p[3]; late = d; waiting = true; p[3] += step; }
            }
            for (int ch = 0; ch < 4; ch++) if (use[ch]) p[ch] += down ? -mod[ch] : mod[ch];
        }
        if (waiting) at(late_at) = late;
        return zero;
    }

    // Register values for a line, as the Hardware Manual derives them.
    static Blit line(uint32_t base, int stride, int x0, int y0, int x1, int y1, bool dot, bool invert) {
        Blit b;
        const int dx = abs(x1 - x0), dy = abs(y1 - y0), major = dx > dy ? dx : dy, minor = dx > dy ? dy : dx;
        const bool steep = dy > dx, minor_back = steep ? x1 < x0 : y1 < y0, major_back = steep ? y1 < y0 : x1 < x0;
        const int d = 4 * minor - 2 * major;
        b.con0 = (x0 & 15) << 12 | 0x0b00 | (invert ? 0x4a : 0xca);
        b.con1 = (d < 0) << 6 | !steep << 4 | minor_back << 3 | major_back << 2 | dot << 1 | 1;
        b.adat = 0x8000; b.bdat = 0xffff;
        b.pt[0] = uint16_t(d); b.pt[2] = b.pt[3] = base + y0 * stride + x0 / 16 * 2;
        b.mod[0] = 4 * minor - 4 * major; b.mod[1] = 4 * minor; b.mod[2] = b.mod[3] = stride;
        b.w = 2; b.h = major + 1;
        return b;
    }
};

inline void draw_line(std::vector<uint16_t> &m, uint32_t base, int stride, int x0, int y0, int x1, int y1, bool dot,
                      bool invert) {
    const int dx = abs(x1 - x0), dy = abs(y1 - y0), major = dx > dy ? dx : dy, minor = dx > dy ? dy : dx;
    int e = 2 * minor - major, last_y = -1;
    for (int i = 0, x = x0, y = y0; i <= major; i++) {
        uint16_t &w = m[(base + y * stride + x / 16 * 2) >> 1];
        const uint16_t bit = 0x8000 >> (x & 15);
        if (!dot || y != last_y) w = invert ? w ^ bit : w | bit;
        last_y = y;
        const bool both = e >= 0;
        e += both ? 2 * minor - 2 * major : 2 * minor;
        if (dx >= dy || both) x += x1 < x0 ? -1 : 1;
        if (dy > dx || both) y += y1 < y0 ? -1 : 1;
    }
}

// Display. ---------------------------------------------------------------------------------------
// A random picture: bitplanes in any mode with scrolling and modulos, eight
// sprites with attachment, and random priorities. Horizontal positions count
// lores pixels as DIWSTRT does.
struct Scene {
    static constexpr uint16_t DONT_CARE = 0xffff;
    static constexpr int WIDTH = 912, HEIGHT = 320, LEFT = 4;    // position X is at 14 MHz pixel 2X + LEFT

    std::vector<uint16_t> ram = std::vector<uint16_t>(1 << 18);
    std::vector<std::pair<int, uint16_t>> regs;
    uint32_t copper = 0x1000;

    bool hires, ham, dual;
    int planes, scroll[2], mod[2], hstart, hstop, vstart, vstop, ddfstrt, ddfstop, front[2];
    bool second_first;
    uint16_t color[32];
    uint32_t bpl[6], spr[8];
    int first_line, last_line;

    Scene(Random &r, bool ntsc) {
        static const char kinds[] = {'p', 'p', 'h', 'd', 'a', 'e', 'd', 'h'};
        const char kind = kinds[r.below(8)];
        hires = kind == 'h'; ham = kind == 'a'; dual = kind == 'd';
        planes = kind == 'a' || kind == 'e' ? 6 : hires ? 1 + r.below(4) : dual ? 2 + r.below(5) : 1 + r.below(5);
        for (int i = 0; i < 2; i++) {
            scroll[i] = r.below(hires ? 8 : 16);
            mod[i] = r.below(33) * 2 - 32;
            front[i] = r.below(5);
        }
        second_first = r.below(2);
        ddfstrt = (hires ? 0x3c : 0x38) + 8 * r.below(3); ddfstop = (hires ? 0xd4 : 0xd0) - 8 * r.below(4);
        // Hold and modify needs to see the line from its first pixel.
        hstart = origin() + (ham ? 0 : r.below(40)); hstop = 0x1c1 - r.below(30);
        vstart = 0x2c + r.below(20); vstop = (ntsc ? 0xf4 : 0x12c) - r.below(30);
        first_line = ntsc ? 24 : 30; last_line = ntsc ? 255 : 305;
        for (auto &w : ram) { w = r.next(); if (r.below(3) == 0) w &= r.next() & r.next(); }
        for (auto &c : color) c = r.next() & 0xfff;
        for (int p = 0; p < 6; p++) bpl[p] = 0x10000 + 0x9000 * p + 2 * r.below(64);
        for (int s = 0; s < 8; s++) {
            spr[s] = 0x4000 + 0x400 * s;
            uint32_t at = spr[s] >> 1;
            const bool attach = (s & 1) && r.below(2);
            for (int y = 0x2c + r.below(60); y < 0xd0; y += 2 + r.below(60)) {
                const int height = 1 + r.below(24), x = 0x7c + r.below(0x140);
                ram[at++] = (y & 255) << 8 | x >> 1;
                ram[at++] = ((y + height) & 255) << 8 | attach << 7 | (y >> 8) << 2 | ((y + height) >> 8) << 1 | (x & 1);
                at += 2 * height; y += height;
            }
            ram[at] = ram[at + 1] = 0;
        }
        for (int i = 0; i < 32; i++) regs.push_back({0x180 + 2 * i, color[i]});
        regs.push_back({0x100, uint16_t(hires << 15 | planes << 12 | ham << 11 | dual << 10 | 0x200)});
        regs.push_back({0x102, uint16_t(scroll[1] << 4 | scroll[0])});
        regs.push_back({0x104, uint16_t(second_first << 6 | front[1] << 3 | front[0])});
        regs.push_back({0x108, uint16_t(mod[0])}); regs.push_back({0x10a, uint16_t(mod[1])});
        regs.push_back({0x08e, uint16_t(vstart << 8 | hstart)});
        regs.push_back({0x090, uint16_t((vstop & 255) << 8 | (hstop & 255))});
        regs.push_back({0x092, uint16_t(ddfstrt)}); regs.push_back({0x094, uint16_t(ddfstop)});
        // The Copper sets the pointers again in every frame.
        uint32_t at = copper >> 1;
        for (int i = 0; i < 6; i++) at = move32(at, 0x0e0 + 4 * i, bpl[i]);
        for (int i = 0; i < 8; i++) at = move32(at, 0x120 + 4 * i, spr[i]);
        ram[at++] = 0xffff; ram[at] = 0xfffe;
    }

    std::string name() const {
        return std::string(hires ? "hires" : ham ? "hold and modify" : dual ? "dual playfield" : planes == 6 ? "half brite" : "lores") +
               ", " + std::to_string(planes) + " planes";
    }

    std::vector<uint16_t> render() const {
        std::vector<uint16_t> out(WIDTH * HEIGHT, DONT_CARE);
        const int words = ((ddfstop - ddfstrt) / 8 + 1) * (hires ? 2 : 1), sub = hires ? 2 : 1;
        uint32_t p[6];
        for (int i = 0; i < 6; i++) p[i] = bpl[i];
        SpriteDma dma[8];
        for (int s = 0; s < 8; s++) dma[s].load(ram, spr[s]);
        for (int y = 20; y <= last_line; y++) {
            const bool open = y >= vstart && y < vstop;
            for (auto &d : dma) d.line(ram, y);
            uint16_t held = color[0];
            for (int half = 2 * 0x60; half < 2 * 0x1c3; half++) {        // half lores pixels
                const int x = half >> 1;
                int bits = 0;
                const bool shown = open && x >= hstart && x < hstop;
                for (int i = 0; open && i < planes; i++) {
                    // Position within the fetched data, in the mode's own pixels.
                    const int n = (hires ? half : x) - sub * (origin() + scroll[i & 1]);
                    if (n >= 0 && n < 16 * words) bits |= (word(p[i] + n / 16 * 2) >> (15 - n % 16) & 1) << i;
                }
                if (y < first_line) continue;
                out[y * WIDTH + 2 * x + (half & 1) + LEFT] = shown ? pixel(bits, held, dma, x, half & 1) : color[0];
            }
            if (open) for (int i = 0; i < planes; i++) p[i] += 2 * words + mod[i & 1];
        }
        return out;
    }

private:
    int origin() const { return 2 * ddfstrt + (hires ? 9 : 17); }
    uint16_t word(uint32_t a) const { return ram[a >> 1 & (ram.size() - 1)]; }
    uint32_t move32(uint32_t at, int reg, uint32_t v) {
        ram[at] = reg; ram[at + 1] = v >> 16; ram[at + 2] = reg + 2; ram[at + 3] = v;
        return at + 4;
    }

    struct SpriteDma {
        uint32_t at = 0; int vstart = 0, vstop = 0, x = 0; bool attach = false, active = false; uint16_t a = 0, b = 0;
        void load(const std::vector<uint16_t> &m, uint32_t from) {
            at = from >> 1;
            const uint16_t pos = m[at], ctl = m[at + 1];
            at += 2;
            vstart = pos >> 8 | (ctl & 4) << 6; vstop = ctl >> 8 | (ctl & 2) << 7; x = (pos & 255) << 1 | (ctl & 1);
            attach = ctl & 0x80; active = false;
        }
        void line(const std::vector<uint16_t> &m, int y) {
            if (active && y == vstop) load(m, at << 1);
            if (vstop > vstart && y == vstart) active = true;
            if (active) { a = m[at]; b = m[at + 1]; at += 2; }
        }
        int pixel(int at_x) const {                            // a sprite starts one pixel after its number
            const int n = at_x - (x + 1);
            return active && n >= 0 && n < 16 ? (a >> (15 - n) & 1) | (b >> (15 - n) & 1) << 1 : 0;
        }
    };

    uint16_t pixel(int bits, uint16_t &held, const SpriteDma *dma, int x, bool second_half) const {
        int shown = bits ? 1 : -1;                             // one playfield has playfield 2's priority
        uint16_t rgb;
        if (dual) {
            int v[2] = {0, 0};
            for (int i = 0; i < 6; i++) v[i & 1] |= (bits >> i & 1) << (i >> 1);
            shown = v[0] && v[1] ? second_first : v[1] ? 1 : v[0] ? 0 : -1;
            rgb = color[shown == 1 ? 8 + v[1] : v[0]];
        } else if (ham) {
            if (!second_half) {
                const int v = bits & 15;
                switch (bits >> 4) {
                case 0: held = color[v]; break;
                case 1: held = (held & 0xff0) | v; break;
                case 2: held = (held & 0x0ff) | v << 8; break;
                case 3: held = (held & 0xf0f) | v << 4; break;
                }
            }
            rgb = held;
        } else
            rgb = bits & 32 ? color[bits & 31] >> 1 & 0x777 : color[bits];
        for (int pair = 0; pair < 4; pair++) {
            const int even = dma[2 * pair].pixel(x), odd = dma[2 * pair + 1].pixel(x);
            if (!even && !odd) continue;
            if (shown >= 0 && pair >= front[shown]) break;
            return color[dma[2 * pair + 1].attach ? 16 + 4 * odd + even : 16 + 4 * pair + (even ? even : odd)];
        }
        return rgb;
    }
};

inline void save_ppm(const std::string &path, const std::vector<uint16_t> &mine, const std::vector<uint16_t> &want) {
    FILE *f = fopen(path.c_str(), "wb");
    if (!f) return;
    fprintf(f, "P6\n%d %d\n255\n", 2 * Scene::WIDTH, Scene::HEIGHT);
    for (int y = 0; y < Scene::HEIGHT; y++)
        for (auto *v : {&mine, &want})
            for (int x = 0; x < Scene::WIDTH; x++) {
                const uint16_t c = (*v)[y * Scene::WIDTH + x];
                for (int s = 8; s >= 0; s -= 4) fputc((c >> s & 15) * 17, f);
            }
    fclose(f);
}

// AmigaDOS tracks. -----------------------------------------------------------------------------------
namespace mfm {
constexpr int SECTORS = 11, SECTOR_WORDS = 544;
struct Encoder {
    std::vector<uint16_t> words;
    void raw(uint16_t w) { words.push_back(w); }
    void data(uint16_t bits) {                               // the clock bits go in between
        bits &= 0x5555;
        const bool before = !words.empty() && (words.back() & 1);
        uint16_t w = bits;
        for (int i = 15; i > 0; i -= 2)
            if (!(bits >> (i - 1) & 1) && !(i == 15 ? before : bits >> (i + 1) & 1)) w |= 1 << i;
        words.push_back(w);
    }
    void block(const std::vector<uint16_t> &v) {             // odd bits first, then the even ones
        for (uint16_t x : v) data(x >> 1);
        for (uint16_t x : v) data(x);
    }
};
inline std::vector<uint16_t> checksum(const std::vector<uint16_t> &v) {
    uint16_t s[2] = {0, 0};
    for (size_t i = 0; i < v.size(); i++) s[i & 1] ^= (v[i] >> 1 ^ v[i]) & 0x5555;
    return {s[0], s[1]};
}
// One track: 11 sectors of 256 words.
inline std::vector<uint16_t> encode(int track, const std::vector<uint16_t> &sectors) {
    Encoder e;
    for (int s = 0; s < SECTORS; s++) {
        std::vector<uint16_t> head = {uint16_t(0xff00 | track), uint16_t(s << 8 | (SECTORS - s))};
        const std::vector<uint16_t> body(sectors.begin() + s * 256, sectors.begin() + s * 256 + 256);
        e.data(0); e.data(0); e.raw(0x4489); e.raw(0x4489);
        e.block(head);
        e.block(std::vector<uint16_t>(8, 0));
        head.resize(10, 0);
        e.block(checksum(head)); e.block(checksum(body)); e.block(body);
    }
    return e.words;
}
// Finds the sectors in a buffer whose words start at a sync word. Returns how
// many different ones have good checksums and the right track number.
inline int decode(const std::vector<uint16_t> &w, int track, std::vector<uint16_t> &sectors) {
    sectors.assign(SECTORS * 256, 0);
    int found = 0;
    for (size_t i = 0; i + SECTOR_WORDS < w.size(); i++) {
        if (w[i] != 0x4489 || w[i + 1] == 0x4489) continue;
        auto block = [&](size_t at, int n) {
            std::vector<uint16_t> v;
            for (int k = 0; k < n; k++) v.push_back((w[at + k] & 0x5555) << 1 | (w[at + n + k] & 0x5555));
            return v;
        };
        const size_t at = i + 1;
        std::vector<uint16_t> head = block(at, 2), label = block(at + 4, 8), body = block(at + 28, 256);
        const int s = head[1] >> 8;
        std::vector<uint16_t> covered = head;
        covered.insert(covered.end(), label.begin(), label.end());
        if (head[0] != (0xff00 | track) || s >= SECTORS || (found >> s & 1)) continue;
        if (checksum(covered) != block(at + 20, 2) || checksum(body) != block(at + 24, 2)) continue;
        for (int k = 0; k < 256; k++) sectors[s * 256 + k] = body[k];
        found |= 1 << s;
    }
    return __builtin_popcount(found);
}
}  // namespace mfm
