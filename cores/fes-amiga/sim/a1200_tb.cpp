// SPDX-License-Identifier: GPL-3.0-or-later
// Boots a 512 KB ROM on the A1200 with the FES 68EC020, or with the 68030 card (A1200_CARD).
// The AmigaNext takes AROS's two ROMs, that of F80000 first, in one file of 1 MB.
//   Va1200_sim_top --rom FILE [--adf FILE] [--hdf FILE [--hdf-out FILE]] [--ntsc] [--fast-ram] [--frames N] [--every N] [--picture FILE.ppm]
//                  [--expect CRC] [--seed N] [--trace N]
// --every saves a picture every N frames and says how far the floppy has got, --trace prints the last N bus cycles.
#include "Va1200_sim_top.h"
#include "Va1200_sim_top___024root.h"
#include "verilated.h"
#include <cstdint>
#include <cstdio>
#include <cstdlib>
#include <deque>
#include <functional>
#include <string>
#include <vector>

#ifndef EXT_ROM
#define EXT_ROM 0                                             // the AmigaNext takes a second ROM after the first
#endif

static const int WIDTH = 1824, HEIGHT = 320;                  // 35 ns pixels, lines

static uint32_t crop(const std::vector<uint32_t>& frame, const std::string& path) {
    const int LEFT = 392, TOP = 26, W = 1432, H = 286;
    FILE* f = path.empty() ? nullptr : fopen(path.c_str(), "wb");
    if (f) fprintf(f, "P6\n%d %d\n255\n", W / 2, 2 * H);
    uint32_t crc = ~0u;
    for (int y = 0; y < 2 * H; y++)
        for (int x = 0; x < W; x += 2) {
            uint32_t c = frame[(TOP + y / 2) * WIDTH + (LEFT + x) % WIDTH];
            if (f) { fputc(c >> 16, f); fputc(c >> 8, f); fputc(c, f); }
            crc ^= c;
            for (int i = 0; i < 24; i++) crc = crc >> 1 ^ (crc & 1 ? 0xedb88320 : 0);
        }
    if (f) fclose(f);
    return ~crc;
}
static std::vector<uint8_t> load(const std::string& path) {
    FILE* f = fopen(path.c_str(), "rb");
    if (!f) { printf("cannot open %s\n", path.c_str()); exit(2); }
    fseek(f, 0, SEEK_END); std::vector<uint8_t> v(ftell(f)); rewind(f);
    v.resize(fread(v.data(), 1, v.size(), f)); fclose(f);
    return v;
}

int main(int argc, char** argv) {
    std::string rom, adf, hdf, hdf_out, picture; int frames = 50, every = 0, seed = 1; size_t trace = 0; bool ntsc = false, fast = false, check = false; uint32_t expect = 0;
    for (int i = 1; i < argc; i++) {
        std::string a = argv[i];
        auto next = [&] { if (++i == argc) { printf("%s needs a value\n", a.c_str()); exit(2); } return argv[i]; };
        if (a == "--rom") rom = next();
        else if (a == "--adf") adf = next();
        else if (a == "--hdf") hdf = next();
        else if (a == "--hdf-out") hdf_out = next();
        else if (a == "--picture") picture = next();
        else if (a == "--frames") frames = atoi(next());
        else if (a == "--every") every = atoi(next());
        else if (a == "--seed") seed = atoi(next());
        else if (a == "--trace") trace = atoi(next());
        else if (a == "--expect") { expect = strtoul(next(), nullptr, 16); check = true; }
        else if (a == "--ntsc") ntsc = true;
        else if (a == "--fast-ram") fast = true;
        else { printf("unknown option %s\n", a.c_str()); return 2; }
    }
    if (rom.empty()) { puts("--rom is missing"); return 2; }
    VerilatedContext ctx; ctx.randReset(2); ctx.randSeed(seed);
    Va1200_sim_top t{&ctx};
    auto image = load(rom), disk = adf.empty() ? std::vector<uint8_t>() : load(adf), hard = hdf.empty() ? disk : load(hdf);
    if (hdf.empty()) hard.clear();
    if (image.size() != 1 << 19 && !(EXT_ROM && image.size() == 1 << 20)) { printf("%s has the wrong size\n", rom.c_str()); return 2; }
    auto& r = *t.rootp;
#ifdef A1200_CARD
    // The DE25-Nano's first SDRAM chip, in halfwords; the model keeps its banks one after the other.
    auto& chip = r.a1200_sim_top__DOT__chip__BRA__0__KET____DOT__model__DOT__mem;
    auto cell = [&](uint32_t at) -> SData& { return chip[(at >> 10 & 3) << 23 | (at >> 12) << 10 | (at & 1023)]; };
    for (uint32_t i = 0; i < 1 << 20; i++) cell(i) = 0;
    for (uint32_t i = 0; i < image.size() / 2; i++) cell(0x180000 + i) = image[2 * i] << 8 | image[2 * i + 1];
#else
    for (size_t i = 0; i < 1 << 17; i++)
        r.a1200_sim_top__DOT__rom[i] = image[4 * i] << 24 | image[4 * i + 1] << 16 | image[4 * i + 2] << 8 | image[4 * i + 3];
    for (size_t i = 0; i < 1 << 18; i++) r.a1200_sim_top__DOT__ram[i] = 0;
    for (size_t i = 0; i < 1 << 20; i++) r.a1200_sim_top__DOT__fast[i] = 0;
#endif
    t.ntsc = ntsc; t.fast_ram = fast; t.fd_disk_in = !disk.empty(); t.fd_protect = 0; t.fd_raw = disk.size() == 168 * 16384; t.fd_ack = 0; t.fd_rdata = 0; t.hd_present = !hard.empty(); t.hd_sectors = hard.size() / 512;
    t.hd_done = t.hd_buf_we = 0; t.hd_buf_addr = 0; t.hd_buf_wdata = 0; t.key_valid = 0; t.key_up = 0;
    t.key_code = 0; t.joy0_n = t.joy1_n = 15; t.fire0_n = t.fire1_n = 3; t.rst = 1; t.clk = 0;
#ifdef A1200_CARD
    // The clocks of one PLL: a clk in twelfths, of which clk3 rises at 0, 4 and 8 and cpu_clk at 0 and 6.
    std::function<void()> fall_of_all, &fall = fall_of_all;
    fall_of_all = [&] {
        t.clk3 = 0; t.eval(); t.clk3 = 1; t.cpu_clk = 0; t.eval(); t.clk3 = 0; t.cpu_clk = 1; t.clk = 0; t.eval(); t.clk3 = 1; t.eval();
        t.clk3 = 0; t.cpu_clk = 0; t.eval();
    };
#ifdef FAST_CARD
    // Here cpu_clk rises at 0, 2, 4, 6, 8 and 10.
    fall_of_all = [&] {
        for (int i = 1; i < 12; i++) { t.cpu_clk = !(i & 1); if (i == 2 || i == 6 || i == 10) t.clk3 = 0; if (i == 4 || i == 8) t.clk3 = 1; if (i == 6) t.clk = 0; t.eval(); }
    };
#endif
    auto rise = [&] { t.clk = t.clk3 = t.cpu_clk = 1; t.eval(); };
    t.clk3 = t.cpu_clk = 0;
    uint32_t before[2] = {};                                 // what the chips saw before the reset does not count
#else
    auto fall = [&] { t.clk = 0; t.eval(); };
    auto rise = [&] { t.clk = 1; t.eval(); };
#endif

    std::vector<uint32_t> frame(WIDTH * HEIGHT), last;
    int n = 0, last_y = 0; bool as = true; uint64_t clocks = 0;
    std::deque<std::string> log; long fd_words = 0; int hd_at = -2000, hd_read = 0, hd_written = 0;
    while (n < frames) {
        if (clocks == 64) {
            t.rst = 0;
#ifdef A1200_CARD
            for (int i = 0; i < 2; i++) before[i] = t.violations[i];
#endif
        }
        fall();
        int y = t.video_y;
        if (y < last_y) {
            last = frame; n++;
            if (every && n % every == 0)
                printf("frame %d: %ld words from the floppy, now at cylinder %d; %d sectors read and %d written on the hard disk; the processor is at %06x\n",
                       n, fd_words, int(t.fd_addr) / 5632, hd_read, hd_written, t.o_addr), fflush(stdout);
            if (every && n % every == 0 && !picture.empty()) {
                size_t dot = picture.rfind('.');
                crop(last, picture.substr(0, dot) + "_" + std::to_string(n) + picture.substr(dot));
            }
        }
        last_y = y;
        frame[(y % HEIGHT) * WIDTH + (t.video_x * 2 + !(t.phase & 1)) % WIDTH] = t.rgb;
#ifdef A1200_CARD
        const bool as_n = t.c_as_n, rw = t.c_rw; const uint32_t addr = t.c_addr, din = t.c_din, dout = t.c_dout;
#else
        const bool as_n = t.o_as_n, rw = t.o_rw; const uint32_t addr = t.o_addr, din = t.o_din, dout = t.o_dout;
#endif
        if (trace && as && !as_n) {
            char b[80]; snprintf(b, sizeof b, "%llu %s %06x", (unsigned long long)clocks, rw ? "read" : "write", addr);
            log.push_back(b); if (log.size() > trace) log.pop_front();
        }
        if (trace && !as && as_n) { char b[20]; snprintf(b, sizeof b, " %08x", rw ? din : dout); if (!log.empty()) log.back() += b; }
        as = as_n;
        if (t.o_halted && clocks > 100) { puts("the processor has halted"); break; }
        bool fd = t.fd_req && !t.fd_ack, we = t.fd_we; size_t at = size_t(t.fd_addr) * 2; uint16_t w = t.fd_wdata;
        uint16_t q = fd && at + 1 < disk.size() ? disk[at] << 8 | disk[at + 1] : 0;
        // The hard disk moves a word a clock, after a pause. A word that the drive gives comes a clock after its address.
        const bool hd = t.hd_req && !t.hd_done, hd_we = t.hd_we; const size_t sector = size_t(t.hd_lba) * 512; const uint16_t hd_q = t.hd_buf_rdata;
        rise();
        t.hd_done = t.hd_buf_we = 0;
        if (hd) {
            const int i = hd_at++;
            if (!hd_we && i >= 0 && i < 256) {
                t.hd_buf_we = 1; t.hd_buf_addr = i; t.hd_buf_wdata = hard[sector + i * 2] << 8 | hard[sector + i * 2 + 1];
            }
            if (hd_we && i >= 0 && i < 256) t.hd_buf_addr = i;
            if (hd_we && i >= 2) { hard[sector + i * 2 - 4] = hd_q >> 8; hard[sector + i * 2 - 3] = hd_q; }
            if (i == (hd_we ? 257 : 256)) { t.hd_done = 1; hd_at = -2000; (hd_we ? hd_written : hd_read)++; }
        }
        if (fd && we && at + 1 < disk.size()) { disk[at] = w >> 8; disk[at + 1] = w; }
        fd_words += fd;
        t.fd_ack = fd; t.fd_rdata = q;
        clocks++;
    }
    for (auto& s : log) puts(s.c_str());
#ifdef A1200_CARD
    if (t.violations[0] != before[0] || t.violations[1] != before[1]) { puts("the SDRAM chips' rules were broken"); return 1; }
#endif
    if (!hdf_out.empty()) {
        FILE* f = fopen(hdf_out.c_str(), "wb");
        if (!f || fwrite(hard.data(), 1, hard.size(), f) != hard.size() || fclose(f)) { printf("cannot write %s\n", hdf_out.c_str()); return 2; }
    }
    uint32_t crc = last.empty() ? 0 : crop(last, picture);
    printf("%s %d frames, picture %08x\n", ntsc ? "NTSC" : "PAL", n, crc);
    if (check && crc != expect) { printf("the picture should be %08x\n", expect); return 1; }
    return n < frames;
}
