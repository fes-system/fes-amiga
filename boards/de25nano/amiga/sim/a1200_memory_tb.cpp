// SPDX-License-Identifier: GPL-3.0-or-later
// Random traffic on every port of the A1200's SDRAM controller at once, against
// a copy of what the memory should hold. The chip model counts broken timing rules.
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

    // One machine clock. The inputs change just after its edge.
    void clock() {
        for (int i = 0; i < 3; i++) {
            t.clk3 = 1; t.eval();
            if (t.clk) machine();
            t.eval();
            t.clk3 = 0; t.eval();
            // What the next edge of the machine clock sees.
            if (i == 2) {
                if (t.phase >= 5) compare(ram, t.ram_rdata, "chip bus read");
                if (t.cpu_ack && !t.cpu_we) { cpu = cpu_next; cpu_reads++; }
                compare(cpu, t.cpu_rdata, "processor read");
            }
        }
        clocks++;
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
    Bench b;
    b.t.rst = 1; b.t.clk3 = 0;
    for (int i = 0; i < 16; i++) b.clock();
    b.t.rst = 0;
    while (!b.t.ready && b.clocks < 20000) b.clock();
    check(b.t.ready, "the chip is not set up", b.clocks);
    const double rates[][3] = {{1, 0, 0}, {0, 1, 0}, {0.9, 0.9, 0.5}, {1, 1, 1}, {0.3, 0.05, 0.02}, {0.5, 0.3, 1}, {1, 0.6, 0}};
    for (const auto &r : rates) {
        b.ram_rate = r[0]; b.cpu_rate = r[1]; b.io_rate = r[2];
        for (int i = 0; i < 60000; i++) b.clock();
    }
    b.read_back(4000);
    const double each = double(b.clocks) * 34.92e-3 / b.t.refreshes;
    check(each <= 7.8, "refreshes too far apart", b.clocks);
    check(b.t.violations[0] == 0 && b.t.violations[1] == 0, "the chip's timing rules", b.clocks);
    check(b.compared > 100000, "too few reads compared", b.clocks);
    printf("%llu clocks, %u chip bus reads, %u processor reads, %u compared, %llu from the firmware port\n"
           "a refresh every %.2f us; the processor's longest wait is %llu clocks; %u + %u rules broken; %d failures\n",
           (unsigned long long)b.clocks, b.ram_reads, b.cpu_reads, b.compared, (unsigned long long)b.io_done, each,
           (unsigned long long)b.cpu_longest, b.t.violations[0], b.t.violations[1], failures);
    return failures != 0;
}
