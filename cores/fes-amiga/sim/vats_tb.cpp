// SPDX-License-Identifier: GPL-3.0-or-later
// Runs one vAmigaTS test disk on the simulated A500 and compares the picture
// with the one the vAmiga emulator made. vats.py runs all of them.
//   vats_tb --boot SHIM --adf TEST.adf [--reference PICTURE.raw] [--save FILE.ppm]
//           [--frames N] [--ntsc] [--ecs | --plus] [--sync] [--slots LINE] [--find REGISTER]
// It prints the number of pixels that differ. --save writes the core's picture,
// the emulator's and the differences side by side, or without a reference the
// core's alone.
//
// The tests are bare-metal programs. The bench reads the load address, offset
// and length from the disk's boot block, puts the program in chip RAM and lets
// vats_boot.S start it, so no Kickstart is needed. The disk stays in DF0, and
// what the program writes to it is not saved.
//
// --sync leaves out the part of the picture in which a test's program looks for
// the beam in a loop of its own: that depends on where the processor was before.
//
// To see why a picture differs, --slots prints who had each slot of a line of the
// last frame and which registers were written, and --find the owners of the slots
// around each access to a register, given as its offset, such as 0x88.
#include "Va500_sim_top.h"
#include "Va500_sim_top___024root.h"
#include "verilated.h"
#include <algorithm>
#include <cstdint>
#include <cstdio>
#include <cstdlib>
#include <string>
#include <vector>

// Pictures of 14 MHz pixels. The emulator's begin at pixel 200 of line 26, and
// their last eight columns are already part of the next line.
static constexpr int WIDTH = 912, HEIGHT = 320;
static constexpr int REF_W = 716, REF_H = 285, REF_X = 200, REF_Y = 26, USED_W = 708;

static std::vector<uint8_t> load(const std::string &path) {
    FILE *f = fopen(path.c_str(), "rb");
    if (!f) { fprintf(stderr, "cannot open %s\n", path.c_str()); exit(2); }
    std::vector<uint8_t> v;
    for (int c; (c = fgetc(f)) != EOF;) v.push_back(c);
    fclose(f);
    return v;
}
static uint32_t be32(const uint8_t *p) { return p[0] << 24 | p[1] << 16 | p[2] << 8 | p[3]; }

// The emulator's picture as 12-bit colours. Where the beam is off it draws dark grey, or in some pictures a
// pattern of two greys at the start of the line.
struct Reference {
    std::vector<uint16_t> pixel = std::vector<uint16_t>(REF_W * REF_H);
    std::vector<uint8_t> off = std::vector<uint8_t>(REF_W * REF_H);
    bool profiled = false;       // newer pictures went through a colour profile

    explicit Reference(const std::string &path) {
        if (path.empty()) return;
        const auto raw = load(path);
        if (raw.size() != pixel.size() * 3) { fprintf(stderr, "%s is not a picture\n", path.c_str()); exit(2); }
        const uint8_t brightest = *std::max_element(raw.begin(), raw.end());
        profiled = brightest >= 0xeb && brightest <= 0xed;
        auto grey = [&](size_t i) { return raw[3 * i] == raw[3 * i + 1] && raw[3 * i] == raw[3 * i + 2] ? raw[3 * i] : 0; };
        for (size_t i = 0; i < pixel.size(); i++) {
            pixel[i] = level(raw[3 * i]) << 8 | level(raw[3 * i + 1]) << 4 | level(raw[3 * i + 2]);
            off[i] = grey(i) == 0x11;
        }
        for (int row = 0; row < REF_H; row++) {
            int x = 0;
            while (x < USED_W && (grey(row * REF_W + x) == 0x44 || grey(row * REF_W + x) == 0x22)) x++;
            if (x >= 16) std::fill_n(off.begin() + row * REF_W, x, 1);
        }
    }
    int level(int v) const {
        static const int profile[16] = {0, 7, 16, 28, 43, 56, 72, 89, 106, 123, 141, 159, 178, 197, 216, 236};
        if (!profiled) return std::min((v + 8) / 16, 15);
        int best = 0;
        for (int i = 1; i < 16; i++) if (abs(profile[i] - v) < abs(profile[best] - v)) best = i;
        return best;
    }
    // The profile makes the darkest levels black.
    bool same(uint16_t mine, uint16_t ref) const {
        for (int s = 0; s < 12; s += 4) {
            const int a = mine >> s & 15, b = ref >> s & 15;
            if (a != b && !(profiled && b == 0 && a <= 2)) return false;
        }
        return true;
    }
};

int main(int argc, char **argv) {
    std::string boot, adf, reference, save;
    int frames = 12, slots = -1, find = -1;
    int agnus = 0, denise = 0;
    bool ntsc = false, sync = false;
    for (int i = 1; i < argc; i++) {
        const std::string a = argv[i];
        auto next = [&] { if (i + 1 == argc) { fprintf(stderr, "%s needs a value\n", a.c_str()); exit(2); } return argv[++i]; };
        if (a == "--boot") boot = next();
        else if (a == "--adf") adf = next();
        else if (a == "--reference") reference = next();
        else if (a == "--save") save = next();
        else if (a == "--frames") frames = atoi(next());
        else if (a == "--slots") slots = strtol(next(), nullptr, 0);
        else if (a == "--find") find = strtol(next(), nullptr, 0);
        else if (a == "--ntsc") ntsc = true;
        else if (a == "--ecs") agnus = 1;                  // an A500 with the later Agnus
        else if (a == "--plus") agnus = denise = 1;        // an A500+
        else if (a == "--sync") sync = true;
        else { fprintf(stderr, "unknown argument %s\n", a.c_str()); return 2; }
    }
    VerilatedContext ctx;
    Va500_sim_top t{&ctx};
    auto &ram = t.rootp->a500_sim_top__DOT__ram;
    auto &rom = t.rootp->a500_sim_top__DOT__rom;
    for (int i = 0; i < 5 << 18; i++) ram[i] = 0;
    for (int i = 0; i < 1 << 18; i++) rom[i] = 0xffff;
    const auto shim = load(boot);
    for (size_t i = 0; i + 1 < shim.size(); i += 2)
        rom[i / 2] = rom[(i / 2) + (1 << 17)] = shim[i] << 8 | shim[i + 1];
    // The vector numbers that an Amiga reads from the end of its ROM.
    for (int i = 0; i < 8; i++) rom[(1 << 18) - 8 + i] = 0x18 + i;

    // lea address,a5 / move.l #length,36(a1) / move.l a5,40(a1) / move.l #offset,44(a1)
    auto disk = load(adf);
    int at = 12;
    while (at < 64 && !(disk[at] == 0x4b && disk[at + 1] == 0xf9 && disk[at + 6] == 0x23 && disk[at + 7] == 0x7c)) at += 2;
    if (at == 64) { fprintf(stderr, "unknown boot block\n"); return 3; }
    const uint32_t entry = be32(&disk[at + 2]), length = be32(&disk[at + 8]), offset = be32(&disk[at + 20]);
    for (uint32_t i = 0; i < length && offset + i + 1 < disk.size(); i += 2)
        ram[((entry + i) & 0x7ffff) >> 1] = disk[offset + i] << 8 | disk[offset + i + 1];
    ram[0x7f0 / 2] = entry >> 16; ram[0x7f2 / 2] = entry;      // vats_boot.S jumps there

    t.clk = 0; t.rst = 1; t.ntsc = ntsc; t.agnus_type = agnus; t.denise_type = denise; t.chip_mask = agnus ? 1 : 0; t.gayle = t.ide_drive = t.ide_irq_i = 0; t.slow_ram = 1; t.ext_rom = 0;
    t.b_as_n = t.b_uds_n = t.b_lds_n = t.b_rw = t.b_vma_n = 1;
    t.fd_disk_in = 1; t.fd_protect = 0; t.fd_second = 1; t.fd_ack = 0; t.key_valid = 0;
    t.joy0_n = t.joy1_n = 0xf; t.fire0_n = t.fire1_n = t.mid_n = 3; t.ser_rxd = 1; t.par_i = 0xff;
    std::vector<uint16_t> picture(WIDTH * HEIGHT);
    static const char owner[] = ".RDABSCbc#";                  // the owners of agnus.sv
    std::string chart, before;
    int after = 0, frame = 0, y = 0;
    for (uint64_t n = 0;; n++) {
        t.clk = 0; t.eval();
        if (n == 64) t.rst = 0;
        if (n > 64) {
            if (t.video_y < y && ++frame == frames) break;
            y = t.video_y;
            if (t.phase & 1) picture[y * WIDTH + t.video_x] = t.rgb;       // two clocks per pixel
        }
        if (frame == frames - 1) {
            const char who = owner[t.dbg_owner];
            if (find >= 0 && t.phase == 7) {
                before += who;
                if (before.size() > 16) before.erase(0, 1);
                if (t.dbg_rga * 2 == find) {
                    printf("line %3d slot %02x %c data %04x  %s|", y, t.dbg_hpos, who, t.dbg_cdb, before.c_str());
                    after = 24;
                } else if (after) { putchar(who); if (!--after) putchar('\n'); }
            }
            // The picture leaves one slot late: in slot 0 it still belongs to the line before.
            if (y + (t.dbg_hpos == 0) == slots) {
                if (t.phase == 5) chart += who;
                if (t.phase == 7 && t.dbg_rga_we && who != 'B' && who != 'R')
                    printf("  %02x %c %03x=%04x\n", t.dbg_hpos, who, t.dbg_rga * 2, t.dbg_cdb);
            }
        }
        t.clk = 1; t.eval();
        // The drive's image port: one word per request, answered on the next clock.
        const bool ack = t.fd_req && !t.fd_ack;
        const size_t byte = size_t(t.fd_addr) * 2;
        if (ack && byte + 1 < disk.size()) {
            if (t.fd_we) { disk[byte] = t.fd_wdata >> 8; disk[byte + 1] = t.fd_wdata; }
            t.fd_rdata = disk[byte] << 8 | disk[byte + 1];
        }
        t.fd_ack = ack;
        if (n > uint64_t(frames + 10) * 600000) { fprintf(stderr, "the beam has stopped\n"); return 4; }
    }
    t.final();
    if (slots >= 0) printf("%s\n", chart.c_str());

    const Reference ref(reference);
    std::vector<uint8_t> differs(REF_W * REF_H);
    int count = 0;
    const int rows = reference.empty() ? 0 : ntsc ? 237 : REF_H;   // below an NTSC frame the emulator draws a pattern
    for (int row = 0; row < rows; row++) {
        const uint16_t *a = &picture[(row + REF_Y) * WIDTH + REF_X], *b = &ref.pixel[row * REF_W];
        for (int x = 0; x < USED_W; x++) {
            auto loop = [](uint16_t c) { return c == 0xf0f || c == 0x606 || c == 0xa0a || c == 0x404 || c == 0; };
            if (ref.off[row * REF_W + x] || (sync && row < 40 && loop(a[x]) && loop(b[x]))) continue;
            if (!ref.same(a[x], b[x])) { differs[row * REF_W + x] = 1; count++; }
        }
    }
    if (rows) printf("%d\n", count);
    if (!save.empty() && (count || !rows)) {
        FILE *f = fopen(save.c_str(), "wb");
        if (!f) { fprintf(stderr, "cannot write %s\n", save.c_str()); return 2; }
        const int width = (rows ? 3 : 1) * REF_W;
        fprintf(f, "P6\n%d %d\n255\n", width, REF_H);
        for (int row = 0; row < REF_H; row++)
            for (int x = 0; x < width; x++) {
                const int i = row * REF_W + x % REF_W;
                const uint16_t c = x < REF_W ? picture[(row + REF_Y) * WIDTH + std::min(REF_X + x, 907)]
                                 : x < 2 * REF_W ? ref.pixel[i] : differs[i] ? 0xfff : 0;
                for (int s = 8; s >= 0; s -= 4) fputc((c >> s & 15) * 17, f);
            }
        fclose(f);
    }
    return 0;
}
