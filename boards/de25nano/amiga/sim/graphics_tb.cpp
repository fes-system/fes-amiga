// SPDX-License-Identifier: GPL-3.0-or-later
// Random work for the graphics board: writes, reads, fills and copies, against a plain model of its memory, while the
// Amiga's picture and a disk use the same master. The host's memory answers late, applies a write only when it
// answers it, and checks the bus's rules. The frames that the host would see are checked, too.
//   --seed N, --rate: print how long full screens take instead
#include "Vgraphics_top.h"
#include "verilated.h"
#include <cstdio>
#include <cstdlib>
#include <cstring>
#include <deque>
#include <random>
#include <vector>
static const uint32_t WINDOW = 1u << 28, HALF = (1u << 27) + (1u << 20), SIZE = 127u << 20, REGS = 0x7FF0000;
static Vgraphics_top *t;
static std::vector<uint8_t> mem(WINDOW), model(SIZE);
static std::mt19937 rng;
static uint64_t now = 0;
static bool rate = false;
static unsigned slow = 8;                              // clocks until an answer, at least
static uint32_t roll(uint32_t n) { return rng() % n; }
[[noreturn]] static void fail(const char *what, uint32_t a = 0, uint32_t b = 0, uint32_t c = 0) {
    printf("FAIL at %llu: %s %x %x %x\n", (unsigned long long)now, what, a, b, c); exit(1);
}
struct Beat { uint32_t at; uint8_t data[16]; uint16_t be; };
struct Answer { uint64_t when; bool read; uint32_t at; bool last; std::vector<Beat> beats; };
static std::deque<Answer> reads, writes;
static std::vector<Beat> burst;
static uint32_t burst_at, burst_left = 0;
static int pending_writes = 0;
struct Command { bool read, write; uint32_t at, count; uint32_t data[4]; uint16_t be; } held; static bool holding = false;

// The capture: frames of a few lines with the trailer as the real one writes it.
struct S { uint32_t at; uint32_t count; uint32_t data[4]; uint16_t be; };
static std::deque<S> capture; static uint32_t cap_seq = 1, cap_slot = 0; static bool cap_on = true;
static uint32_t newest = 0; static int direct = 0, copied = 0; static uint32_t last_kind = 0;
static void cap_frame() {
    uint32_t base = 0xA0000 + cap_slot * 0x20000;
    capture.push_back({base + 0x1FFFC, 1, {0, 0, 0, 0}, 0xFFFF});
    capture.push_back({base + 0x1FFFE, 1, {0, 0, cap_seq, 0x36355646}, 0xFF00});
    for (int y = 0; y < 4; y++) {
        uint32_t n = 1 + roll(40);
        for (uint32_t i = 0; i < n; i++) capture.push_back({base + y * 100, n - i, {cap_seq, uint32_t(y), i, 1}, 0xFFFF});
        if (!roll(2)) capture.push_back({0xA0000 + 0x1FFFE, 1, {uint32_t(now), 0x52415354, 0, 0}, 0x00FF});
    }
    capture.push_back({base + 0x1FFFD, 1, {0x36355646, 0, cap_seq, 0xC0000000}, 0xFFFF});
    capture.push_back({base + 0x1FFFC, 1, {cap_seq, 0x00100010, 1, 0}, 0xFFFF});
    cap_seq++; cap_slot = (cap_slot + 1) % 3;
}
static uint32_t word(uint32_t at) { uint32_t v; memcpy(&v, &mem[at], 4); return v; }
static uint32_t want_start = 0, want_stride = 5120; static bool want_known = false;
static void committed(uint32_t slot) {                  // a sequence number was written
    uint32_t trailer = 0xA00000 + slot * 0x200000 + 0x1FFFC0, seq = word(trailer);
    if (!seq) return;
    if (seq != newest + 1) fail("sequence", seq, newest, slot);
    newest = seq;
    if (word(trailer + 16) == 0x31445646) {
        direct++; last_kind = 1;
        if (word(trailer + 20) || word(trailer + 24) || word(trailer + 28) || word(trailer + 44) || word(trailer + 56) != (720u << 16 | 1280) || word(trailer + 60))
            fail("trailer", word(trailer + 44), word(trailer + 56));
        if (want_known && (word(trailer + 48) != HALF + want_start || word(trailer + 52) != want_stride)) fail("picture's place", word(trailer + 48), word(trailer + 52));
    } else {
        copied++; last_kind = 2;
        if (word(trailer + 44) != 0x36355646 || word(trailer + 40) != seq || word(trailer + 24) != seq) fail("the Amiga's trailer", word(trailer + 40), word(trailer + 24), seq);
    }
}
static bool disk_busy = false, disk_reading; static uint32_t disk_at; static uint8_t disk_data[16];
static void tick() {
    // One clock of the machine is six of the processor.
    static bool vsync_next = false;
    t->clk = 0; t->fast_clk = 0; t->eval();
    now++;
    // Host side inputs for this clock.
    t->win_waitrequest = rate ? 0 : !roll(4);
    t->win_readdatavalid = 0; t->win_writeresponsevalid = 0;
    if (!reads.empty() && reads.front().when <= now && (rate || roll(5))) {
        t->win_readdatavalid = 1; memcpy(&t->win_readdata[0], &mem[reads.front().at], 16);
    } else for (int i = 0; i < 4; i++) t->win_readdata[i] = rng();
    if (!writes.empty() && writes.front().when <= now && (rate || roll(3))) t->win_writeresponsevalid = 1;
    t->clocks = now;
    t->vsync = vsync_next; vsync_next = rate ? now % 470000 == 0 : !roll(300);
    if (capture.empty() && cap_on && !roll(20)) cap_frame();
    static bool shown = false;
    if (!capture.empty() && (shown || roll(3))) {
        shown = true; auto &c = capture.front();
        t->s_write = 1; t->s_address = c.at; t->s_burstcount = c.count; memcpy(&t->s_writedata[0], c.data, 16); t->s_byteenable = c.be;
    } else t->s_write = 0;
    if (!disk_busy && !rate && !roll(60)) {
        disk_busy = true; disk_reading = roll(2); disk_at = 0x1800000 + 16 * roll(64); for (auto &b : disk_data) b = rng();
        t->disk_req = 1; t->disk_we = !disk_reading; t->disk_addr = disk_at >> 4; memcpy(&t->disk_wdata[0], disk_data, 16);
    }
    t->eval();
    // What the bus takes at the edge.
    bool wait = t->win_waitrequest;
    if (!t->rst && t->win_read && t->win_write) fail("read and write");
    Command c{!t->rst && t->win_read, !t->rst && t->win_write, t->win_address, t->win_burstcount, {}, uint16_t(t->win_byteenable)};
    memcpy(c.data, &t->win_writedata[0], 16);
    if (holding && (c.read != held.read || c.write != held.write || c.at != held.at || c.count != held.count ||
                    (c.write && (c.be != held.be || memcmp(c.data, held.data, 16))))) fail("a waiting command changed", held.at, c.at);
    holding = (c.read || c.write) && wait; held = c;
    if (t->win_writeresponsevalid) {
        for (auto &b : writes.front().beats) for (int i = 0; i < 16; i++) if (b.be >> i & 1) mem[b.at + i] = b.data[i];
        uint32_t at = writes.front().beats[0].at;
        bool seq = at >= 0xA00000 && at < 0x1000000 && (at & 0x1FFFFF) == 0x1FFFC0;
        writes.pop_front(); pending_writes--;
        if (seq) committed((at - 0xA00000) >> 21);
    }
    if (t->win_readdatavalid) reads.pop_front();
    if (!wait && c.read) {
        if (burst_left) fail("read within a write");
        uint32_t at = c.at - 0x80000000u;
        if (at + 16 * c.count > WINDOW || !c.count || (at & 15)) fail("read address", at);
        if ((at ^ (at + 16 * c.count - 1)) >> 12) fail("read burst crosses a page", at, c.count);
        if (reads.size() + c.count > 512) fail("too many reads");
        for (uint32_t i = 0; i < c.count; i++) reads.push_back({now + slow + (rate ? 0 : roll(20)), true, at + 16 * i, false, {}});
    }
    if (!wait && c.write) {
        uint32_t at = c.at - 0x80000000u;
        if (!burst_left) { burst_left = c.count; burst_at = at; burst.clear(); if (++pending_writes > 16) fail("too many writes"); }
        Beat b; b.at = burst_at + 16 * burst.size(); b.be = c.be; memcpy(b.data, c.data, 16);
        if (b.be && b.at >= 1u << 27 && b.at < HALF) fail("a write to the hard disk's page", b.at);
        if (b.at + 16 > WINDOW || (burst_at ^ b.at) >> 12) fail("write address", b.at);
        burst.push_back(b);
        if (!--burst_left) writes.push_back({now + slow + (rate ? 0 : roll(20)), false, burst_at, true, burst});
    }
    if (t->s_write && !t->s_waitrequest) { capture.pop_front(); shown = false; }
    for (int i = 0; i < 6; i++) {
        t->fast_clk = 1; if (i == 0) t->clk = 1;
        t->eval();
        if (i == 0) {
            if (disk_busy && t->disk_done) {
                disk_busy = false; t->disk_req = 0;
                if (disk_reading && memcmp(&t->disk_rdata[0], &mem[disk_at], 16)) fail("disk read", disk_at);
                if (!disk_reading && memcmp(disk_data, &mem[disk_at], 16)) fail("disk write", disk_at);
            }
        }
        extern void fast(); fast();
        if (i == 2) t->clk = 0;
        t->fast_clk = 0; t->eval();
    }
}
// The processor: one operand at a time, on the fast clock.
struct Op { bool we; uint32_t at; int n; uint32_t v; bool check; };
static std::deque<Op> ops; static bool busy = false; static int gap = 0; static uint32_t result;
void fast() {
    if (busy) {
        if (t->ack) {
            auto &o = ops.front(); busy = false; t->req = 0;
            uint32_t got = t->rdata & (o.n == 0 ? 0xFF : o.n == 1 ? 0xFFFF : ~0u);
            if (!o.we) { result = got; if (o.check && got != o.v) fail("read", o.at, got, o.v); }
            ops.pop_front(); gap = rate ? 3 : roll(6) ? roll(6) : roll(80);
        }
    } else if (gap) gap--;
    else if (!ops.empty()) {
        auto &o = ops.front(); busy = true;
        t->req = 1; t->we = o.we; t->addr = o.at; t->size = o.n; t->wdata = o.v;
    }
}
static void run() { for (int i = 0; !ops.empty(); i++) { tick(); if (i > 300000) fail("stuck"); } }
static void put(uint32_t at, int n, uint32_t v) {
    ops.push_back({true, at, n, n == 2 ? v : v | uint32_t(rng()) << (8 << n), false});
    for (int i = 0; i < 1 << n; i++) model[at + i] = v >> 8 * ((1 << n) - 1 - i);
}
static void look(uint32_t at, int n) {
    uint32_t v = 0; for (int i = 0; i < 1 << n; i++) v = v << 8 | model[at + i];
    ops.push_back({false, at, n, v, true});
}
static void reg(uint32_t at, uint32_t v) { ops.push_back({true, REGS + at, 2, v, false}); }
static uint32_t pixel(uint32_t p) { uint32_t v; memcpy(&v, &model[4 * p], 4); return v; }
static void blit(bool copy, uint32_t s, uint32_t d, uint32_t sstep, uint32_t dstep, uint32_t w, uint32_t h, uint32_t colour) {
    reg(0x20, 4 * s); reg(0x24, 4 * d); reg(0x28, 4 * sstep); reg(0x2C, 4 * dstep); reg(0x30, h << 16 | w); reg(0x34, colour);
    reg(0x38, copy ? 2 : 1);
    std::vector<uint32_t> from(w * h);
    if (copy) for (uint32_t y = 0; y < h; y++) for (uint32_t x = 0; x < w; x++) from[y * w + x] = pixel(s + y * sstep + x);
    uint32_t c = __builtin_bswap32(colour);
    for (uint32_t y = 0; y < h; y++) for (uint32_t x = 0; x < w; x++) memcpy(&model[4 * (d + y * dstep + x)], copy ? &from[y * w + x] : &c, 4);
}
static void settle() {                                  // reading the status until nothing is left to do
    do { ops.push_back({false, REGS + 0x10, 2, 0, false}); run(); } while (result & 1);
    if (result != 0x24680002) fail("status", result);
    for (int i = 0; i < 100 || !writes.empty(); i++) tick();
}
int main(int argc, char **argv) {
    unsigned seed = 1; setvbuf(stdout, nullptr, _IOLBF, 0);
    for (int i = 1; i < argc; i++) { if (!strcmp(argv[i], "--seed")) seed = atoi(argv[++i]); else if (!strcmp(argv[i], "--rate")) rate = true; }
    rng.seed(seed); srand48(seed); Verilated::randSeed(seed); Verilated::randReset(2);
    t = new Vgraphics_top;
    t->rst = 1; t->hold = 0; t->req = 0; t->disk_req = 0; cap_on = false;
    for (int i = 0; i < 20; i++) tick();
    t->rst = 0; cap_on = !rate;
    for (int i = 0; i < 20; i++) tick();
    const uint32_t AREA = 1 << 18;                      // bytes that the random work stays in
    if (rate) {
        slow = argc > 3 ? atoi(argv[3]) : 28;           // about a microsecond
        auto time = [&](const char *what) { uint64_t a = now; settle(); printf("%s: %.2f ms\n", what, 8 * (now - a - 100) / 28375.0); };
        // An eighth of the work, for time's sake.
        blit(false, 0, 0, 0, 1280, 1280, 90, 0x336699); time("fill of 1280 x 720");
        blit(true, 0, 1280 * 720, 1280, 1280, 1280, 90, 0); time("copy of 1280 x 720");
        blit(true, 1280 * 16, 0, 1280, 1280, 1280, 88, 0); time("scroll by 16 lines");
        blit(true, 5, 2000002, 1280, 1280, 1280, 90, 0); time("the same, unaligned");
        for (int i = 0; i < 8192; i++) put(4 * i, 2, i); time("256 KiB of long words written");
        for (int i = 0; i < 2048; i++) look(4 * i, 2); time("64 KiB of long words read");
        if (memcmp(&mem[HALF], &model[0], SIZE)) fail("memory"); 
        puts("PASS"); return 0;
    }
    for (uint32_t i = 0; i < AREA; i += 4) { uint32_t v = rng(); memcpy(&mem[HALF + i], &v, 4); memcpy(&model[i], &v, 4); }
    ops.push_back({false, REGS, 2, 0xFE500001, true});
    int fills = 0, copies = 0, singles = 0, shows = 0;
    for (int round = 0; round < 250; round++) {
        int kind = roll(10);
        if (kind < 5) {
            uint32_t at = roll(AREA - 256);
            for (int i = roll(60); i >= 0; i--, singles++) {
                int n = roll(3); uint32_t a = roll(3) ? at : at + roll(200);
                if (roll(3)) put(a, n, n == 2 ? rng() : n ? rng() & 0xFFFF : rng() & 0xFF); else look(a, n);
                at += roll(4) ? 1 << n : 0; if (at > AREA - 256) at = 0;
            }
        } else if (kind < 9) {
            uint32_t w = 1 + roll(roll(2) ? 12 : 700), h = 1 + roll(w > 100 ? 12 : 40), pixels = AREA / 4;
            uint32_t step = w + roll(300);
            bool copy = roll(3), over = roll(2);
            uint32_t d = roll(pixels - step * h), s, other = step;
            if (over) { int32_t v = int32_t(d) + int32_t(roll(3) ? roll(9) : roll(2 * step + 1)) * (roll(2) ? 1 : -1); s = v < 0 ? 0 : uint32_t(v) > pixels - step * h ? pixels - step * h : v; }
            else {                                      // two places that don't meet
                uint32_t half = pixels / 2; other = w + roll(300);
                if (step * h > half || other * h > half) continue;
                d = roll(half - step * h + 1); s = half + roll(half - other * h + 1); if (roll(2)) { std::swap(d, s); std::swap(step, other); }
            }
            blit(copy, s, d, other, step, w, h, rng()); copy ? copies++ : fills++;
        } else {
            want_known = false; run(); settle();
            bool on = roll(2);
            want_start = 64 * roll(1000); want_stride = 5120 + 64 * roll(20);
            reg(0x08, want_start); reg(0x0C, want_stride); reg(0x04, on); settle(); shows++;
            for (int i = 0; i < 4000; i++) tick();
            want_known = true;
            if (t->show != on) fail("control");
            if (last_kind != (on ? 1u : 2u)) fail("the wrong picture", last_kind, on);
            int before = direct;
            for (int i = 0; i < 2000; i++) tick();
            if (on && direct != before) fail("a frame without a change");
            if (on) { put(0, 0, rng() & 0xFF); settle(); for (int i = 0; i < 3000; i++) tick(); if (direct == before) fail("a change without a frame"); }
        }
        if (!roll(8)) { run(); t->hold = 1; int n = 0; for (int i = 0; i < 900; i++) { tick(); n = t->idle ? n + 1 : 0; }
            if (n < 100) fail("not idle when held");
            // The host stops only a machine that starts anew, but here the blitter's command is lost.
            t->hold = 0; settle(); memcpy(&model[0], &mem[HALF], AREA); }
        if (!roll(4)) { settle(); if (memcmp(&mem[HALF], &model[0], AREA)) { for (uint32_t i = 0; i < AREA; i++) if (mem[HALF + i] != model[i]) fail("memory", i, mem[HALF + i], model[i]); } }
    }
    settle();
    if (memcmp(&mem[HALF], &model[0], AREA)) fail("memory at the end");
    printf("PASS seed %u: %d operands, %d fills, %d copies, %d switches; %d frames of the board's, %d of the Amiga's\n", seed, singles, fills, copies, shows, direct, copied);
}
