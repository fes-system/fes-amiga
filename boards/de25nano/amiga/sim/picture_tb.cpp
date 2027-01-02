// SPDX-License-Identifier: GPL-3.0-or-later
// amiga_picture with a beam that changes between 50 and 60 Hz, as software does
// with BEAMCON0: every field after the first two of its kind arrives as one whole
// frame of the right size, pixel for pixel. One field that ends early, as after a
// write to VPOSW, changes nothing.
#include "Vamiga_picture.h"
#include "verilated.h"
#include <cstdint>
#include <cstdio>
#include <cstring>
#include <random>
#include <vector>

namespace {
struct Bench {
    Vamiga_picture t;
    std::mt19937 random{1};
    std::vector<uint16_t> sent, got = std::vector<uint16_t>(1024 * 512);
    std::vector<size_t> starts;               // where each line of this field starts in sent
    int frames = 0, width = 0, height = 0, wrong = 0;

    void clock(bool phase0) {
        t.phase0 = phase0;
        t.clk = 0; t.eval();
        t.clk = 1; t.eval();
        if (t.line_we)
            for (int i = 0; i < 8; i++) got[t.line_y * 1024 + t.line_beat * 8 + i] = t.line_data[i / 2] >> i % 2 * 16;
        if (!t.frame_done) return;
        frames++; width = t.frame_width; height = t.frame_height;
        if (t.frame_beats * 8 != width) wrong++;
        const bool pal = height == 286;
        for (int y = 0; y < height; y++)
            for (int x = 0; x < width; x++)
                wrong += got[y * 1024 + x] != sent[starts[(pal ? 26 : 21) + y] + (pal ? 214 : 212) + x];
    }
    // A field; NTSC's lines alternate between 908 and 912 pixels.
    void field(int lines, bool pal) {
        std::vector<size_t> next;
        // The last frame's last line may end in this field's first.
        for (int y = 0; y < lines; y++) {
            next.push_back(sent.size());
            if (y == 1) starts = next;
            else if (y > 1) starts.push_back(sent.size());
            for (int x = 0; x < (!pal && y % 2 ? 912 : 908); x++) {
                const uint16_t c = random();
                sent.push_back(c);
                t.video_x = x; t.video_y = y;
                t.rgb = (c >> 11) << 19 | (c >> 5 & 63) << 10 | (c & 31) << 3;
                clock(true); clock(false);
            }
        }
    }
};
}

int main(int argc, char **argv) {
    const bool ntsc = argc > 1 && !strcmp(argv[1], "--ntsc");     // what the machine starts in
    Bench b;
    b.t.ntsc = ntsc;
    b.t.rst = 1; b.t.video_x = b.t.video_y = 0; b.clock(true); b.clock(false); b.t.rst = 0;
    int failures = 0, checks = 0;
    auto check = [&](bool ok, const char *what) { checks++; if (!ok) { failures++; printf("  failed: %s\n", what); } };
    bool was_pal = !ntsc;
    for (const bool pal : {!ntsc, ntsc, !ntsc, ntsc}) {
        // The first two fields after a switch: those of 60 Hz end before a 50 Hz picture does.
        const int before = b.frames;
        for (int i = 0; i < 2; i++) {
            b.field(pal ? 312 : 262, pal);
            b.field(1, pal);                  // to where the last line of its picture ends
        }
        check(b.frames - before == (was_pal && !pal ? 0 : 2), "a frame more or less at a switch");
        was_pal = pal;
        for (int i = 0; i < 4; i++) {         // both kinds of field of an interlaced picture
            const int seen = b.frames;
            b.field((pal ? 312 : 262) + i % 2, pal);
            b.field(1, pal);
            check(b.frames == seen + 1, "a field is not one frame");
            check(b.width == (pal ? 736 : 752) && b.height == (pal ? 286 : 240), "a frame has the wrong size");
            if (i == 1) b.field(262, pal);
        }
    }
    check(b.wrong == 0, "a frame has wrong pixels");
    printf("%s picture: %s. %d checks, %d frames\n", ntsc ? "NTSC" : "PAL", failures ? "FAILED" : "ok", checks, b.frames);
    b.t.final();
    return failures != 0;
}
