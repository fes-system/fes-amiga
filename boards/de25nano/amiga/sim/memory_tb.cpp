// SPDX-License-Identifier: GPL-3.0-or-later
// Random traffic on every port of the SDRAM layer at once, against a copy of
// what the memory should hold. The chip model counts broken timing rules.
#include "Vmemory_top.h"
#include "verilated.h"
#include <algorithm>
#include <cstdint>
#include <cstdio>
#include <cstdlib>
#include <random>
#include <vector>

namespace {
constexpr size_t MiB = 1 << 20;
int failures = 0;

void check(bool ok, const char *what, uint64_t at) {
    if (!ok && ++failures <= 20) printf("  clock %llu: %s\n", (unsigned long long)at, what);
}

struct Bench {
    Vmemory_top t;
    std::mt19937 random{1};
    uint64_t clocks = 0;
    std::vector<uint8_t> ram = std::vector<uint8_t>(5 * MiB / 2), rom = std::vector<uint8_t>(MiB), disk = rom;

    // What the machine side waits for.
    bool ram_due = false, rom_due = false, rom_known = false, rom_last = false;
    uint16_t ram_want = 0, rom_want = 0;
    double ram_rate = 0, rom_rate = 0;
    // Host and drive.
    bool copy = false;
    uint64_t drive_since = 0, drive_wait = 0, media_since = 0, media_wait = 0;
    unsigned done[4] = {};
    double host_rate = 0, drive_rate = 0;
    size_t upload = 0;                                  // bytes of firmware sent
    std::vector<uint8_t> firmware;

    unsigned pick(unsigned n) { return random() % n; }
    bool chance(double p) { return random() < p * 4294967296.0; }
    static uint16_t word(const std::vector<uint8_t> &m, size_t a) { return m[a * 2] << 8 | m[a * 2 + 1]; }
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
        if (rom_known && t.phase >= 1) check(t.rom_rdata == rom_want, "ROM read", clocks);
        if (t.firmware_ready) upload += 2;
        if (t.media_ready) {
            const size_t a = t.media_addr;
            disk[a] = t.media_data;
            if (t.media_enable & 2) disk[a + 1] = t.media_data >> 8;
            media_wait = std::max(media_wait, clocks - media_since); done[1]++;
        }
        if (t.copy_ready) { check(t.copy_data == disk[t.copy_addr], "copy to the host", clocks); done[2]++; }
        if (t.drive_ack) {
            const size_t a = t.drive_addr;
            if (t.drive_we) { disk[a * 2] = t.drive_wdata >> 8; disk[a * 2 + 1] = t.drive_wdata; }
            else check(t.drive_rdata == word(disk, a), "drive read", clocks);
            drive_wait = std::max(drive_wait, clocks - drive_since); done[3]++;
        }
        taken_ = t.firmware_ready | t.media_ready << 1 | t.copy_ready << 2 | t.drive_ack << 3;
    }

    void machine() {
        t.ram_req = t.rom_req = 0;
        t.ram_we = pick(2); t.ram_be = pick(4); t.ram_addr = random() & 0x1fffff; t.ram_wdata = random();
        t.rom_addr = random() & 0x7ffff;
        if (t.phase == 1) {
            ram_due = false;
            if (chance(ram_rate)) {
                const size_t a = t.ram_addr = place(ram.size() / 2);
                t.ram_req = 1;
                if (t.ram_we) {
                    t.ram_be = 1 + pick(3);
                    if (t.ram_be & 2) ram[a * 2] = t.ram_wdata >> 8;
                    if (t.ram_be & 1) ram[a * 2 + 1] = t.ram_wdata;
                } else { ram_due = true; ram_want = word(ram, a); }
            }
            if (rom_due) { rom_due = false; rom_known = true; }
        }
        if (t.phase == 5) {
            // Two colour clocks to a CPU bus cycle.
            if (!rom_last && chance(rom_rate)) {
                const size_t a = t.rom_addr = pick(firmware.size() / 2);
                t.rom_req = 1; rom_due = true; rom_known = false; rom_want = word(rom, a);
            }
            rom_last = t.rom_req;
        }
    }

    void host() {
        if (taken_ & 1 || clocks == 1) t.firmware_enable = 0;
        if (taken_ & 2) t.media_enable = 0;
        if (taken_ & 4) t.copy_req = 0;
        if (taken_ & 8) t.drive_req = 0;
        taken_ = 0;
        if (upload < firmware.size()) {
            t.firmware_addr = upload; t.firmware_enable = 3;
            t.firmware_data = firmware[upload] | firmware[upload + 1] << 8;
        }
        if (!t.media_enable && !t.copy_req && chance(host_rate)) {
            if (copy) { t.copy_req = 1; t.copy_addr = place(MiB); }
            else {
                t.media_addr = std::min<size_t>(place(MiB), MiB - 2); t.media_data = random();
                t.media_enable = chance(0.2) ? 1 : 3; media_since = clocks;
            }
            copy = chance(0.5);
        }
        if (!t.drive_req && chance(drive_rate)) {
            t.drive_req = 1; t.drive_we = pick(2); t.drive_addr = place(MiB / 2); t.drive_wdata = random();
            drive_since = clocks;
        }
    }

private:
    unsigned taken_ = 0;
};
}  // namespace

int main(int argc, char **argv) {
    Verilated::commandArgs(argc, argv);
    Bench b;
    b.t.rst = 1; b.t.media_enable = b.t.copy_req = b.t.drive_req = b.t.firmware_enable = 0;
    for (int i = 0; i < 16; i++) b.clock();
    b.t.rst = 0;
    const uint64_t start = b.clocks;
    while (!b.t.ready && b.clocks < start + 20000) b.clock();
    check(b.t.ready, "the chip never became ready", b.clocks);
    printf("Power-up: %.0f us\n", (b.clocks - start) * 0.03492);

    for (auto &v : b.firmware = std::vector<uint8_t>(MiB / 4)) v = b.random();
    std::copy(b.firmware.begin(), b.firmware.end(), b.rom.begin());
    const uint64_t load = b.clocks;
    while (b.upload < b.firmware.size() && b.clocks < load + 3000000) b.clock();
    check(b.upload == b.firmware.size(), "the firmware never arrived", b.clocks);
    printf("Firmware: 256 KB in %.0f ms\n", (b.clocks - load) * 34.92e-6);

    struct { const char *name; double ram, rom, host, drive; int clocks; } loads[] = {
        {"everything at once", 1, 1, 1, 0.02, 2000000}, {"light", 0.5, 0.3, 0.01, 0.01, 1000000},
        {"idle machine", 0, 0, 1, 0, 400000}};
    for (auto &l : loads) {
        b.ram_rate = l.ram; b.rom_rate = l.rom; b.host_rate = l.host; b.drive_rate = l.drive;
        b.drive_wait = b.media_wait = 0;
        for (auto &d : b.done) d = 0;
        const uint64_t from = b.clocks, refreshed = b.t.refreshes;
        for (int i = 0; i < l.clocks; i++) b.clock();
        const double us = (b.clocks - from) * 0.03492;
        printf("%-18s %6u host writes, %6u copies, %6u drive words; the longest waits are %llu and %llu clocks; "
               "a refresh every %.2f us\n", l.name, b.done[1], b.done[2], b.done[3], (unsigned long long)b.media_wait,
               (unsigned long long)b.drive_wait, us / (b.t.refreshes - refreshed));
    }
    check(b.t.violations[0] == 0 && b.t.violations[1] == 0, "the chip saw broken timing rules", b.clocks);
    printf("%s, %d failed\n", failures ? "FAILED" : "Memory: ok", failures);
    return failures != 0;
}
