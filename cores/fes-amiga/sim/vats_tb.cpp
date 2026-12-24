// SPDX-License-Identifier: GPL-3.0-or-later
// Runs one bare-metal test program on the simulated A500 and saves a frame.
//   vats_tb --boot shim.bin --adf test.adf --out frame.bin [--frames N]
//           [--last N] [--ntsc] [--user] [--slots V] [--find R] [--ram chip.bin]
// The program is the payload of the ADF's boot block: the bench reads the
// load address, offset and length from it and puts the payload in chip RAM.
// The disk stays in DF0, and what the program writes to it is not saved.
// --last saves the last N frames, one after the other, instead of only one.
// --slots prints who owned each slot of line V and which registers were
// written. --find prints the owners of the slots around every access to
// register R (an offset such as 0x88). --ram saves the chip RAM at the end.
#include "Va500_sim_top.h"
#include "Va500_sim_top___024root.h"
#include "verilated.h"
#include <cstdint>
#include <cstdio>
#include <cstdlib>
#include <cstring>
#include <string>
#include <vector>

static std::vector<uint8_t> load(const std::string &p) {
    std::vector<uint8_t> v;
    FILE *f = fopen(p.c_str(), "rb");
    if (!f) { fprintf(stderr, "cannot open %s\n", p.c_str()); exit(2); }
    fseek(f, 0, SEEK_END); v.resize(ftell(f)); rewind(f);
    if (fread(v.data(), 1, v.size(), f) != v.size()) exit(2);
    fclose(f);
    return v;
}
static uint32_t be32(const uint8_t *p) { return p[0] << 24 | p[1] << 16 | p[2] << 8 | p[3]; }

int main(int argc, char **argv) {
    std::string boot, adf, out, ramfile;
    int frames = 12, last = 1, slots = -1, find = -1; bool ntsc = false; uint16_t sr = 0x2000;
    for (int i = 1; i < argc; i++) {
        std::string a = argv[i];
        if (a == "--boot") boot = argv[++i];
        else if (a == "--adf") adf = argv[++i];
        else if (a == "--out") out = argv[++i];
        else if (a == "--ram") ramfile = argv[++i];
        else if (a == "--frames") frames = atoi(argv[++i]);
        else if (a == "--last") last = atoi(argv[++i]);
        else if (a == "--slots") slots = strtol(argv[++i], nullptr, 0);
        else if (a == "--find") find = strtol(argv[++i], nullptr, 0);
        else if (a == "--ntsc") ntsc = true;
        else if (a == "--user") sr = 0x0010;      // the system leaves X set
    }
    auto *ctx = new VerilatedContext;
    auto *t = new Va500_sim_top{ctx};
    auto &ram = t->rootp->a500_sim_top__DOT__ram;
    auto &rom = t->rootp->a500_sim_top__DOT__rom;
    for (int i = 0; i < 1 << 19; i++) ram[i] = 0;
    for (int i = 0; i < 1 << 18; i++) rom[i] = 0xffff;
    auto b = load(boot);
    for (size_t i = 0; i + 1 < b.size(); i += 2) {
        rom[i / 2] = b[i] << 8 | b[i + 1];
        rom[(i / 2) + (1 << 17)] = rom[i / 2];
    }
    // Interrupt vector numbers, which an Amiga reads from the end of its ROM.
    for (int i = 0; i < 8; i++) rom[(1 << 18) - 8 + i] = 0x18 + i;
    auto d = load(adf);
    // lea dest,a5 / move.l #len,36(a1) / move.l a5,40(a1) / move.l #off,44(a1)
    uint32_t dest = 0x70000, len = 0xce00, off = 0x400;
    bool found = false;
    for (int i = 12; i < 64; i += 2)
        if (d[i] == 0x4b && d[i + 1] == 0xf9 && d[i + 6] == 0x23 && d[i + 7] == 0x7c) {
            dest = be32(&d[i + 2]); len = be32(&d[i + 8]); off = be32(&d[i + 20]); found = true; break;
        }
    if (!found) { fprintf(stderr, "unrecognised boot block\n"); return 3; }
    for (uint32_t i = 0; i < len && off + i + 1 < d.size(); i += 2)
        ram[((dest + i) & 0x7ffff) >> 1] = d[off + i] << 8 | d[off + i + 1];
    ram[0x7f0 / 2] = dest >> 16; ram[0x7f2 / 2] = dest & 0xffff; ram[0x7f4 / 2] = sr;

    t->rst = 1; t->ntsc = ntsc; t->slow_ram = 1;
    t->b_as_n = t->b_uds_n = t->b_lds_n = t->b_rw = t->b_vma_n = 1;
    t->fd_disk_in = 1; t->fd_protect = 0;
    t->joy0_n = t->joy1_n = 0xf; t->fire0_n = t->fire1_n = t->mid_n = 3; t->ser_rxd = 1; t->par_i = 0xff;
    std::vector<uint16_t> img(912 * 320 * last, 0);
    int frame = 0, last_v = 0;
    static const char *own = ".RDABSCbc#";
    std::string chart, recent;
    int after = 0;
    for (uint64_t n = 0;; n++) {
        t->clk = 0; t->eval();
        if (n == 64) t->rst = 0;
        if (n > 64) {
            int v = t->video_y;
            if (v < last_v && ++frame == frames) break;
            last_v = v;
            // One sample per 14 MHz pixel.
            const int nth = frame - (frames - last);
            if (nth >= 0 && (t->phase & 1)) img[(nth * 320 + v) * 912 + t->video_x] = t->rgb;
            if (frame == frames - 1) {
                if (find >= 0 && t->phase == 7) {
                    recent += own[t->dbg_owner];
                    if (recent.size() > 16) recent.erase(0, 1);
                    if (t->dbg_rga * 2 == find) {
                        printf("line %3d slot %02x %c data %04x  %s|", v, t->dbg_hpos, own[t->dbg_owner],
                               t->dbg_cdb, recent.c_str());
                        after = 24;
                    } else if (after) {
                        putchar(own[t->dbg_owner]);
                        if (!--after) putchar('\n');
                    }
                }
                // The video position leaves one slot late, so in slot 0 it
                // still names the previous line.
                const int line = v + (t->dbg_hpos == 0);
                if (line == slots && t->phase == 5) chart += own[t->dbg_owner];
                if (line == slots && t->phase == 7 && t->dbg_rga_we && t->dbg_owner != 4 && t->dbg_owner != 1)
                    printf("  %02x %c %03x=%04x\n", t->dbg_hpos, own[t->dbg_owner], t->dbg_rga * 2, t->dbg_cdb);
            }
        }
        t->clk = 1; t->eval();
        // The drive's image port: one word per request, answered on the next clock.
        const bool ack = t->fd_req && !t->fd_ack;
        const size_t at = size_t(t->fd_addr) * 2;
        if (ack && at + 1 < d.size()) {
            if (t->fd_we) { d[at] = t->fd_wdata >> 8; d[at + 1] = t->fd_wdata & 0xff; }
            t->fd_rdata = d[at] << 8 | d[at + 1];
        }
        t->fd_ack = ack;
        if (n > uint64_t(frames + 10) * 600000) { fprintf(stderr, "timeout\n"); return 4; }
    }
    if (slots >= 0) printf("%s\n", chart.c_str());
    if (!out.empty()) {
        FILE *f = fopen(out.c_str(), "wb");
        fwrite(img.data(), 2, img.size(), f); fclose(f);
    }
    if (!ramfile.empty()) {
        FILE *f = fopen(ramfile.c_str(), "wb");
        for (int i = 0; i < 1 << 18; i++) { fputc(ram[i] >> 8, f); fputc(ram[i] & 0xff, f); }
        fclose(f);
    }
    t->final();
    return 0;
}
