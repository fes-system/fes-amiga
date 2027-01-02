// SPDX-License-Identifier: GPL-3.0-or-later
// Random traffic on every port of the A1200's SDRAM controller at once, against
// a copy of what the memory should hold, and on the 68030 card's beside it. The chip model counts broken timing rules.
#include "Va1200_memory_top.h"
#include "verilated.h"
#include <cstdint>
#include <cstdio>
#include <random>
#include <unordered_map>

namespace {
int failures = 0;

void check(bool ok, const char *what, uint64_t at) {
    if (!ok && ++failures <= 20) printf("  clock %llu: %s\n", (unsigned long long)at, what);
}

struct Bench {
    Va1200_memory_top t;
    std::mt19937_64 random{1};
    uint64_t clocks = 0;
    // By halfword; a halfword that nothing has written yet is not compared.
    struct Half { uint16_t value = 0; uint8_t known = 0; };
    std::unordered_map<uint32_t, Half> memory;

    double ram_rate = 0, cpu_rate = 0, io_rate = 0;
    unsigned ram_reads = 0, cpu_reads = 0, compared = 0;
    uint64_t cpu_wait = 0, cpu_longest = 0, io_done = 0;

    bool chance(double p) { return (random() >> 32) < p * 4294967296.0; }
    // Each port has rows of its own, in shared banks, so that the order of two
    // ports' accesses does not matter. Most fall in a few rows.
    uint32_t place(unsigned port) {
        const uint32_t row = chance(0.7) ? random() % 3 : random() % 2000;
        return (row * 4 + port) << 12 | (random() & 0xfff);
    }
    void store(uint32_t at, uint64_t data, unsigned be, int halves) {
        for (int i = 0; i < halves; i++) {
            const int shift = 16 * (halves - 1 - i), b = be >> 2 * (halves - 1 - i) & 3;
            const uint16_t mask = (b & 2 ? 0xff00 : 0) | (b & 1 ? 0xff : 0);
            Half &h = memory[at + i];
            h.value = (h.value & ~mask) | (data >> shift & mask);
            h.known |= b;
        }
    }
    struct Want { bool due = false; uint64_t value = 0, mask = 0; };
    Want load(uint32_t at, int halves) {
        Want w{true};
        for (int i = 0; i < halves; i++) {
            const Half h = memory.count(at + i) ? memory[at + i] : Half{};
            w.value = w.value << 16 | h.value;
            w.mask = w.mask << 16 | (h.known & 2 ? 0xff00 : 0) | (h.known & 1 ? 0xff : 0);
        }
        return w;
    }
    Want ram, cpu, cpu_next;

    void compare(const Want &w, uint64_t got, const char *what) {
        if (!w.due) return;
        compared += w.mask != 0;
        check(((got ^ w.value) & w.mask) == 0, what, clocks);
    }

    // The card's bus: cycles that begin and end with the machine's clock. Every long word is announced
    // half a clock before the processor takes it.
    double card_rate = 0, burst_rate = 0.5;
    bool card_on = false, card_due = false, card_end = false;
    int card_beats = 0, card_beat = 0, card_start = 0;
    unsigned card_reads = 0, card_words = 0, card_writes = 0;
    uint64_t card_wait = 0, card_first = 0, card_longest = 0;
    std::unordered_map<uint32_t, Half> card_memory;
    void card_begin() {
        if (card_end) { t.fast_read = t.fast_write = 0; card_on = card_end = false; return; }
        if (card_on) { card_wait++; return; }
        t.fast_wdata = random();
        if (!t.ready || !chance(card_rate)) return;
        const uint32_t area = chance(0.8) ? random() % 64 : random() & 0xffffff;
        t.fast_addr = chance(0.3) ? t.fast_addr ^ (random() & 7) : area;
        card_on = true; card_beat = 0; card_wait = 1;
        t.fast_be = 1 + random() % 15;
        if (chance(0.35)) {
            t.fast_write = 1; card_writes++;
            std::swap(memory, card_memory); store(t.fast_addr * 2, t.fast_wdata, t.fast_be, 2); std::swap(memory, card_memory);
        } else { t.fast_read = 1; card_beats = chance(burst_rate) ? 4 : 1; card_reads++; }
    }
    void card_middle() {                                   // the processor samples STERM
        if (!card_on || card_end) return;
        const int word = (t.fast_addr + card_beat) & 3;
        if (t.fast_write) card_end = t.fast_taken;
        else if (t.fast_hit && t.fast_valid >> word & 1) {
            if (!card_beat) { card_first += card_wait; if (card_wait > card_longest) card_longest = card_wait; }
            card_due = true; card_end = ++card_beat == card_beats;
        }
    }
    void card_take() {
        if (!card_due) return;
        card_due = false; card_words++;
        const int word = (t.fast_addr + card_beat - 1) & 3;
        std::swap(memory, card_memory); const Want w = load((t.fast_addr & ~3u | word) * 2, 2); std::swap(memory, card_memory);
        compare(w, t.fast_line[word], "card read");
    }

    // One machine clock. The inputs change just after its edge.
    void clock() {
        for (int i = 0; i < 3; i++) {
            t.clk3 = 1; t.eval();
            if (t.clk) { machine(); card_begin(); }
            t.eval();
            t.clk3 = 0; t.eval();
            if (i == 1) card_middle();
            if (i == 2) card_take();
            // What the next edge of the machine clock sees.
            if (i == 2) {
                if (t.phase >= 5) compare(ram, t.ram_rdata, "chip bus read");
                if (t.cpu_ack && !t.cpu_we) { cpu = cpu_next; cpu_reads++; }
                compare(cpu, t.cpu_rdata, "processor read");
            }
        }
        clocks++;
    }

    // Both chips sleep, and wake with what they held. The machine has to be quiet.
    uint64_t asleep = 0;
    void nap(int length) {
        const double rates[4] = {ram_rate, cpu_rate, io_rate, card_rate};
        ram_rate = cpu_rate = io_rate = card_rate = 0;
        for (int i = 0; i < 200; i++) clock();
        t.park = 1;
        int i = 0;
        for (; !t.parked && i < 200; i++) clock();
        check(t.parked, "the chips don't go to sleep", clocks);
        const int slept = t.sleeps[0];
        asleep += length;
        for (i = 0; i < length; i++) { clock(); check(t.parked, "the chips don't stay asleep", clocks); }
        check(t.sleeps[0] == slept && t.sleeps[1] == slept, "the chips don't sleep together", clocks);
        t.park = 0;
        for (i = 0; i < 40; i++) clock();
        ram_rate = rates[0]; cpu_rate = rates[1]; io_rate = rates[2]; card_rate = rates[3];
    }

    void machine() {
        t.ram_req = 0;
        t.ram_we = random() & 1; t.ram_be = random(); t.ram_addr = random() & 0x7fffff; t.ram_wdata = random();
        if (t.phase == 1) {
            ram.due = false;
            if (t.ready && chance(ram_rate)) {
                const uint32_t at = place(0) & ~3u;
                t.ram_req = 1; t.ram_addr = at >> 2;
                if (t.ram_we) store(at, t.ram_wdata, t.ram_be, 4);
                else { ram = load(at, 4); ram_reads++; }
            }
        }
        const bool ended = cpu_acked_;
        cpu_acked_ = t.cpu_ack;
        if (ended) {
            t.cpu_req = 0;
            if (cpu_wait > cpu_longest) cpu_longest = cpu_wait;
        }
        if (t.cpu_req) cpu_wait++;
        else if (t.ready && chance(cpu_rate)) {
            const uint32_t at = place(1) & ~1u;
            t.cpu_req = 1; t.cpu_addr = at >> 1; t.cpu_we = chance(0.4); t.cpu_be = 1 + random() % 15;
            t.cpu_wdata = random(); cpu_wait = 0;
            if (t.cpu_we) store(at, t.cpu_wdata, t.cpu_be, 2);
            else { cpu_next = load(at, 2); cpu.due = false; }
        }
        if (io_acked_) { t.io_req = 0; io_done++; }
        io_acked_ = t.io_ack;
        if (!t.io_req && t.ready && chance(io_rate)) {
                const uint32_t at = place(2);
            t.io_req = 1; t.io_addr = at; t.io_be = 1 + random() % 3; t.io_wdata = random();
            store(at, t.io_wdata, t.io_be, 1);
        }
    }
    // Reads back through the processor's port what the firmware port wrote.
    void read_back(unsigned count) {
        cpu_rate = 0; io_rate = 0; ram_rate = 0.8;
        for (int i = 0; i < 200; i++) clock();
        const uint64_t longest = cpu_longest;
        unsigned done = 0;
        for (auto &[at, h] : memory) {
            if ((at >> 12 & 3) != 2 || done++ == count) continue;
            if (done > count) break;
            cpu_next = load(at & ~1u, 2); cpu.due = false;
            t.cpu_addr = at >> 1; t.cpu_we = 0; t.cpu_req = 1;
            while (!cpu.due) clock();
            clock();
        }
        cpu_longest = longest;
        check(done > count / 2, "too few words from the firmware port", clocks);
    }

private:
    bool cpu_acked_ = false, io_acked_ = false;
};
}  // namespace

int main(int argc, char **argv) {
    Verilated::commandArgs(argc, argv);
    Verilated::randReset(2);
    Bench b;
    b.t.rst = 1; b.t.clk3 = 0;
    for (int i = 0; i < 16; i++) b.clock();
    // The board starts with a retune, before the chips are set up.
    b.t.park = 1; b.t.rst = 0;
    for (int i = 0; i < 5000; i++) b.clock();
    check(b.t.parked && !b.t.ready, "the power-up doesn't wait", b.clocks);
    b.t.park = 0;
    while (!b.t.ready && b.clocks < 25000) b.clock();
    check(b.t.ready, "the chip is not set up", b.clocks);
    // The card's chip is cleared before the card starts, beside the machine's own clearing and the Kickstart.
    auto used = [&] { b.t.survey = !b.t.survey; b.t.eval(); return b.t.used; };
    check(used() > 1 << 24, "the chip should start with noise in it", b.clocks);
    const uint64_t from = b.clocks;
    b.ram_rate = 1; b.io_rate = 0.3;
    while (!b.t.cleared && b.clocks < from + 40000000) { if (b.clocks == from + 6000000) b.ram_rate = b.io_rate = 0; b.clock(); if (b.random() % 50000 == 0) b.nap(b.random() % 3000); }
    check(b.t.cleared && used() == 0, "the card's memory is not cleared", b.clocks);
    printf("card: cleared in %.0f ms\n", (b.clocks - from) * 34.92e-6);
    const double rates[][3] = {{1, 0, 0}, {0, 1, 0}, {0.9, 0.9, 0.5}, {1, 1, 1}, {0.3, 0.05, 0.02}, {0.5, 0.3, 1}, {1, 0.6, 0}};
    for (const auto &r : rates) {
        b.ram_rate = r[0]; b.cpu_rate = r[1]; b.io_rate = r[2];
        for (int i = 0; i < 60000; i++) { b.clock(); if (b.random() % 10000 == 0) b.nap(b.random() % 1000); }
    }
    // With the card, alone at first. The machine's accesses must not notice it.
    const double card_rates[][4] = {{0, 0, 1, 0}, {0, 0, 1, 1}, {1, 0, 1, 0.5}, {0.5, 0.1, 0.5, 0.5}, {0.9, 0.9, 0.2, 0.3}, {1, 1, 1, 1}};
    for (const auto &r : card_rates) {
        b.ram_rate = r[0]; b.cpu_rate = r[1]; b.io_rate = 0; b.card_rate = r[2]; b.burst_rate = r[3];
        const unsigned reads = b.card_reads, words = b.card_words, writes = b.card_writes; const uint64_t first = b.card_first;
        for (int i = 0; i < 80000; i++) { b.clock(); if (b.random() % 10000 == 0) b.nap(b.random() % 1000); }
        printf("card: chip bus %.1f, ROM %.1f, bursts %.1f: %u reads of %u long words and %u writes; the first word after %.2f clocks\n", r[0], r[1], r[3],
               b.card_reads - reads, b.card_words - words, b.card_writes - writes, double(b.card_first - first) / (b.card_reads - reads));
    }
    b.card_rate = 0;
    b.read_back(4000);
    const double each = double(b.clocks - b.asleep) * 34.92e-3 / (b.t.refreshes < b.t.fast_refreshes ? b.t.refreshes : b.t.fast_refreshes);
    check(b.t.sleeps[0] > 50 && !b.t.sleep_faults[0] && !b.t.sleep_faults[1], "the chips don't sleep as they should", b.clocks);
    printf("%d sleeps\n", b.t.sleeps[0]);
    check(each <= 7.8, "refreshes too far apart", b.clocks);
    check(b.t.violations[0] == 0 && b.t.violations[1] == 0 && b.t.violations[2] == 0, "the chip's timing rules", b.clocks);
    check(b.t.collisions == 0, "both chips drive the data lines", b.clocks);
    check(b.card_words > 100000 && b.card_longest < 40, "the card's memory is too slow", b.clocks);
    check(b.compared > 100000, "too few reads compared", b.clocks);
    printf("%llu clocks, %u chip bus reads, %u processor reads, %u compared, %llu from the firmware port\n"
           "a refresh every %.2f us; the processor's longest wait is %llu clocks; %u + %u + %u rules broken; %d failures\n",
           (unsigned long long)b.clocks, b.ram_reads, b.cpu_reads, b.compared, (unsigned long long)b.io_done, each,
           (unsigned long long)b.cpu_longest, b.t.violations[0], b.t.violations[1], b.t.violations[2], failures);
    return failures != 0;
}
