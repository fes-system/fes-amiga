// SPDX-License-Identifier: GPL-3.0-or-later
// The AmigaNext's sound part against a model: a processor on the fast clock fills the queue in random pieces, and each pair
// must come out once, in order, at the rate of the HDMI transmitter. Silence is right only if there is nothing to play.
//   --seed N
#include "Vboard_sound.h"
#include "verilated.h"
#include <cstdio>
#include <cstdlib>
#include <cstring>
#include <deque>
#include <random>
static Vboard_sound *t;
static std::mt19937 rng;
static uint64_t now = 0, ticks = 0, heard = 0, silent = 0;
static uint32_t roll(uint32_t n) { return rng() % n; }
[[noreturn]] static void fail(const char *what, uint32_t a = 0, uint32_t b = 0) {
    printf("FAIL at %llu: %s %x %x\n", (unsigned long long)now, what, a, b); exit(1);
}
static std::deque<uint32_t> queue;                     // what was written and is not heard yet
static bool play = false, allowed = false;
static uint32_t limit = 0;
static uint64_t changed = 0;                           // when the processor did something last
static void clock_edge() {
    t->clk = 1; t->fast_clk = 1; t->eval(); now++;
    const uint32_t out = uint32_t(uint16_t(t->left)) << 16 | uint16_t(t->right);
    static uint32_t last = 0;
    if (t->rst) { now = ticks = changed = last = 0; return; }
    if (now * 21 >= (ticks + 1) * 12416) {             // the next pair's time
        ticks++;
        if (play && !queue.empty() && out == queue.front()) { queue.pop_front(); heard++; }
        else if (out) fail("a wrong pair", out, queue.empty() ? 0 : queue.front());
        else if (play && !queue.empty() && now - changed > 4) fail("silence instead of", queue.front());
        else silent++;
    } else if (out != last) fail("a pair at a wrong time", out, last);
    last = out;
}
static void fast_edge() {
    static int sixth = 0;
    t->clk = sixth < 3 ? t->clk : 0; t->fast_clk = 0; t->eval();
    if (++sixth == 6) { sixth = 0; t->clk = 0; t->eval(); clock_edge(); } else { t->fast_clk = 1; t->eval(); }
}
static uint32_t access(uint32_t at, bool we, uint32_t v) {
    t->req = 1; t->we = we; t->addr = at >> 2; t->wdata = v;
    for (int i = 0; !t->ack; i++) { fast_edge(); if (i > 40) fail("no answer", at); }
    const uint32_t got = t->rdata;
    if (roll(2)) fast_edge();                          // the request lasts until the clock after the answer
    else { fast_edge(); t->req = 0; for (int i = roll(20); i; i--) fast_edge(); }
    t->req = 0; fast_edge(); changed = now;
    return got;
}
static void control(uint32_t v) {
    access(4, true, v); play = v & 1; allowed = v & 2;
    if (v & 4) queue.clear();
}
static void push(uint32_t v) { const bool full = queue.size() == 2048; access(0x10, true, v); if (!full) queue.push_back(v); }
static void rest(int clocks) { for (int i = 0; i < 6 * clocks; i++) fast_edge(); }
static uint32_t status() {
    rest(6);
    size_t before = queue.size(); const uint32_t v = access(0xC, false, 0); const uint32_t n = v & 0xFFF;
    if (n > before || n < queue.size()) fail("the number of pairs", n, before);
    if (before == queue.size()) {
        const bool want = allowed && n <= limit;
        rest(3); if (queue.size() == before && (t->int_n == want || (v >> 30 & 1) != want)) fail("the interrupt", v, limit);
    }
    return v;
}
static uint32_t pair() { uint32_t v; do v = rng(); while (!v || (!queue.empty() && v == queue.back())); return v; }
int main(int argc, char **argv) {
    unsigned seed = 1;
    for (int i = 1; i < argc; i++) if (!strcmp(argv[i], "--seed")) seed = atoi(argv[++i]);
    rng.seed(seed); Verilated::randSeed(seed); Verilated::randReset(2);
    t = new Vboard_sound;
    t->rst = t->fast_rst = 1; t->req = 0; rest(20); t->fast_rst = 0; rest(3); t->rst = 0;
    rest(5);
    if (access(0, false, 0) != 0xFE500101) fail("identity");
    if (status() != 0) fail("status after the reset");
    // Full, and then empty: nothing is lost but what is too much, and it says that it ran out.
    control(4); for (int i = 0; i < 2060; i++) push(pair());
    if (status() != 2048) fail("full");
    control(1); rest(591 * 2100);
    if (!queue.empty() || status() >> 31 != 1) fail("empty", queue.size());
    control(5); if (status()) fail("emptied");
    const uint64_t first = heard; if (first != 2048) fail("pairs heard", first);
    for (int round = 0; round < 150; round++) {
        switch (roll(8)) {
            case 0: limit = roll(2049); access(8, true, limit); break;
            case 1: control(roll(8) | (roll(4) ? 1 : 0)); break;
            case 2: rest(roll(100000)); break;
            case 3: for (int i = roll(3000); i; i--) push(pair()); break;
            case 4: if (roll(8)) break; t->rst = 1; rest(4); t->rst = 0; queue.clear(); play = allowed = false; limit = 0; break;
            default: for (int i = roll(300); i; i--) push(pair()); rest(roll(30000));
        }
        status();
    }
    printf("PASS seed %u: %llu pairs heard, %llu times silence\n", seed, (unsigned long long)heard, (unsigned long long)silent);
}
