// SPDX-License-Identifier: GPL-3.0-or-later
// Random traffic on every port of the SDRAM layer at once, against a copy of
// what the memory should hold. The chip model counts broken timing rules.
#include "Vmemory_top.h"
#include "verilated.h"
#include <cstdint>
#include <cstdio>
#include <cstdlib>
#include <random>
#include <vector>

namespace {
constexpr size_t MiB = 1 << 20;
constexpr uint32_t ROM_BASE = 0x180000, FAST_BASE = 0x400000;     // amiga_board_pkg, in halfwords
int failures = 0;

void check(bool ok, const char *what, uint64_t at) {
    if (!ok && ++failures <= 20) printf("  clock %llu: %s\n", (unsigned long long)at, what);
}

struct Bench {
    Vmemory_top t;
    std::mt19937 random{1};
    uint64_t clocks = 0;
    std::vector<uint8_t> ram = std::vector<uint8_t>(5 * MiB / 2), rom = std::vector<uint8_t>(MiB), fast = std::vector<uint8_t>(8 * MiB);

    // What the machine side waits for.
    bool ram_due = false, cpu_due = false, cpu_known = false, cpu_last = false;
    uint16_t ram_want = 0, cpu_want = 0;
    double ram_rate = 0, cpu_rate = 0;
    unsigned rom_reads = 0, fast_reads = 0, fast_writes = 0;
    // The host: bytes of firmware sent, in pairs that may start at an odd address.
    size_t upload = 0;
    uint64_t since = 0, longest = 0;
    std::vector<uint8_t> firmware;

    unsigned pick(unsigned n) { return random() % n; }
    bool chance(double p) { return random() < p * 4294967296.0; }
    static uint16_t word(const std::vector<uint8_t> &m, size_t a) { return m[a * 2] << 8 | m[a * 2 + 1]; }
    static void store(std::vector<uint8_t> &m, size_t a, uint16_t v, int be) {
        if (be & 2) m[a * 2] = v >> 8;
        if (be & 1) m[a * 2 + 1] = v;
    }
    // Half of the accesses fall in a few rows, where a wrong bank or row shows.
    size_t place(size_t words) { return chance(0.5) ? pick(4096) : random() % words; }

    void clock() {
        t.clk = 1; t.eval(); clocks++;
        machine();
        host();
        t.eval();
        t.clk = 0; t.eval();
        // The next rising edge takes these.
        if (t.phase >= 5 && ram_due) check(t.ram_rdata == ram_want, "chip bus read", clocks);
        if (cpu_known && t.phase >= 1) check(t.cpu_rdata == cpu_want, "ROM or fast RAM read", clocks);
        sent_ = t.firmware_ready && !t.rst;            // before the reset it can be anything
        if (sent_) {
            const int n = t.firmware_enable == 3 ? 2 : 1;
            for (int i = 0; i < n; i++) rom[t.firmware_addr + i] = t.firmware_data >> 8 * i;
            upload += n;
            if (clocks - since > longest) longest = clocks - since;
        }
    }

    // The chips sleep, and wake with what they held. The firmware waits; the machine has to be quiet.
    void nap(int length) {
        const double rates[2] = {ram_rate, cpu_rate};
        ram_rate = cpu_rate = 0;
        for (int i = 0; i < 16; i++) clock();
        t.park = 1;
        int i = 0;
        for (; !t.parked && i < 100; i++) clock();
        check(t.parked, "the chip doesn't go to sleep", clocks);
        const int slept = t.sleeps;
        for (i = 0; i < length; i++) { clock(); check(t.parked, "the chip doesn't stay asleep", clocks); }
        check(t.sleeps == slept, "the chip sleeps in pieces", clocks);
        t.park = 0;
        for (i = 0; i < 40; i++) clock();
        since = clocks;
        ram_rate = rates[0]; cpu_rate = rates[1];
    }

    void machine() {
        t.ram_req = t.cpu_req = 0;
        t.ram_we = pick(2); t.ram_be = pick(4); t.ram_addr = random() & 0x1fffff; t.ram_wdata = random();
        t.cpu_we = pick(2); t.cpu_be = pick(4); t.cpu_addr = random() & 0x1ffffff; t.cpu_wdata = random();
        if (t.phase == 1) {
            ram_due = false;
            if (chance(ram_rate)) {
                const size_t a = t.ram_addr = place(ram.size() / 2);
                t.ram_req = 1;
                if (t.ram_we) { t.ram_be = 1 + pick(3); store(ram, a, t.ram_wdata, t.ram_be); }
                else { ram_due = true; ram_want = word(ram, a); }
            }
            if (cpu_due) { cpu_due = false; cpu_known = true; }
        }
        if (t.phase == 5) {
            // Two colour clocks to a CPU bus cycle.
            if (!cpu_last && chance(cpu_rate)) {
                t.cpu_req = 1;
                cpu_known = false;
                if (upload == firmware.size() && chance(0.3)) {
                    const size_t a = pick(firmware.size() / 2);
                    t.cpu_addr = ROM_BASE + a; t.cpu_we = 0;
                    cpu_due = true; cpu_want = word(rom, a); rom_reads++;
                } else {
                    const size_t a = place(4 * MiB);
                    t.cpu_addr = FAST_BASE + a;
                    if (t.cpu_we) { t.cpu_be = 1 + pick(3); store(fast, a, t.cpu_wdata, t.cpu_be); fast_writes++; }
                    else { cpu_due = true; cpu_want = word(fast, a); fast_reads++; }
                }
            }
            cpu_last = t.cpu_req;
        }
    }

    void host() {
        if (sent_ || clocks == 1) t.firmware_enable = 0;
        if (upload < firmware.size() && !t.firmware_enable) {
            // The first pair is a single byte, so that the rest straddle words.
            const bool pair = upload && upload + 1 < firmware.size();
            t.firmware_addr = upload; t.firmware_enable = pair ? 3 : 1;
            t.firmware_data = firmware[upload] | (pair ? firmware[upload + 1] : pick(256)) << 8;
            since = clocks;
        }
        sent_ = false;
    }

private:
    bool sent_ = false;
};
}  // namespace

int main(int argc, char **argv) {
    Verilated::commandArgs(argc, argv);
    Verilated::randReset(2);
    Bench b;
    b.t.rst = 1; b.t.firmware_enable = 0;
    for (int i = 0; i < 16; i++) b.clock();
    // The board starts with a retune, before the chip is set up.
    b.t.park = 1; b.t.rst = 0;
    for (int i = 0; i < 5000; i++) b.clock();
    check(b.t.parked && !b.t.ready, "the power-up doesn't wait", b.clocks);
    b.t.park = 0;
    const uint64_t start = b.clocks;
    while (!b.t.ready && b.clocks < start + 20000) b.clock();
    check(b.t.ready, "the chip never became ready", b.clocks);
    printf("Power-up: %.0f us\n", (b.clocks - start) * 0.03492);

    // The RAM is cleared while the Kickstart comes in. b.ram and b.fast hold zeros.
    auto used = [&] { b.t.survey = !b.t.survey; b.t.eval(); return b.t.used; };
    check(used() > 4 * MiB, "the chip should start with noise in it", b.clocks);
    for (auto &v : b.firmware = std::vector<uint8_t>(MiB / 2)) v = b.random();
    while (b.t.clearing && b.clocks < start + 80000000) { b.clock(); if (b.pick(50000) == 0) b.nap(b.pick(3000)); }
    for (int i = 0; i < 8; i++) b.clock();                      // the last one is still on its way
    check(!b.t.clearing && used() == 0, "the RAM is not cleared", b.clocks);
    printf("Cleared in %.0f ms\n", (b.clocks - start) * 0.03492e-3);
    check(b.upload == b.firmware.size(), "the firmware never arrived beside the clearing", b.clocks);
    for (size_t i = 0; i < b.firmware.size(); i += 2) {
        b.t.peek_addr = ROM_BASE + i / 2; b.t.eval();
        check(b.t.peek_data == (b.firmware[i] << 8 | b.firmware[i + 1]), "the clearing touched the firmware", b.clocks);
    }
    b.upload = 0;
    for (auto &v : b.firmware) v = b.random();
    struct { const char *name; double ram, cpu; int clocks; } loads[] = {
        {"firmware, held", 0, 0, 0}, {"everything at once", 1, 1, 2000000}, {"light", 0.5, 0.3, 1000000}};
    for (auto &l : loads) {
        b.ram_rate = l.ram; b.cpu_rate = l.cpu;
        b.rom_reads = b.fast_reads = b.fast_writes = 0;
        const uint64_t from = b.clocks, refreshed = b.t.refreshes;
        while (l.clocks ? b.clocks < from + l.clocks : b.upload < b.firmware.size() && b.clocks < from + 5000000) {
            b.clock();
            if (l.ram && b.pick(50000) == 0) b.nap(b.pick(1000));
        }
        const double us = (b.clocks - from) * 0.03492;
        printf("%-18s %6u ROM reads, %6u fast reads, %6u fast writes; a refresh every %.2f us\n", l.name, b.rom_reads,
               b.fast_reads, b.fast_writes, us / (b.t.refreshes - refreshed));
        if (!l.clocks) printf("Firmware: 512 KB in %.0f ms, the longest wait %llu clocks\n", us / 1000,
                              (unsigned long long)b.longest);
    }
    check(b.upload == b.firmware.size(), "the firmware never arrived", b.clocks);
    // Once more with the machine busy.
    b.ram_rate = b.cpu_rate = 1; b.upload = 0;
    for (auto &v : b.firmware) v = b.random();
    for (int i = 0; i < 12000000 && b.upload < b.firmware.size(); i++) b.clock();
    check(b.upload == b.firmware.size(), "the firmware never arrived beside a busy machine", b.clocks);
    for (int i = 0; i < 300000; i++) b.clock();
    check(b.t.sleeps > 100 && b.t.sleep_faults == 0, "the chip doesn't sleep as it should", b.clocks);
    printf("%d sleeps\n", b.t.sleeps);
    check(b.t.violations[0] == 0 && b.t.violations[1] == 0, "the chip saw broken timing rules", b.clocks);
    printf("%s, %d failed\n", failures ? "FAILED" : "Memory: ok", failures);
    return failures != 0;
}
