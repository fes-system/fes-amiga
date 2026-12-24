// SPDX-License-Identifier: GPL-3.0-or-later
// Boots a ROM on the whole A500 with the FES 68000.
//   machine_tb --rom FILE [--ext FILE] [--adf FILE] [--ntsc] [--no-slow-ram] [--one-drive] [--seed N]
//              [--ecs] [--gayle] [--chip-ram KB]
//              [--hdf FILE [--hdf-out FILE]] [--fast 2|4|8]
//              [--frames N] [--every N] [--picture FILE.ppm] [--expect CRC]
// A ROM is a binary of 256 or 512 KB, or $readmemh text such as the diagnostic
// ROM in ../diagnostic. --ext is a second ROM at E00000, as AROS needs. --ecs fits
// the chips of an A500+, --gayle the rest of an A600; --chip-ram is 512, 1024 or 2048.
// --hdf fits a disk ("noise" is one of 4 MB) on the A600's port or on the disk
// controller, --fast megabytes of fast RAM; the disk as it is at the end goes to
// --hdf-out.
// Without --frames the bench expects the diagnostic: it waits for the report in
// chip RAM, moves the controls, and fails if a test failed or if the CRC of the
// last picture is not the expected one. --every saves a picture every N frames.
// What the program sends through the serial port at 115200 baud is printed line by
// line, with the number of the frame each line began in.
#include "bus.h"
#include "models.h"
#include <cstring>

static std::vector<uint8_t> load(const std::string &path) {
    FILE *f = fopen(path.c_str(), "rb");
    if (!f) { fprintf(stderr, "cannot open %s\n", path.c_str()); exit(2); }
    std::vector<uint8_t> v;
    for (int c; (c = fgetc(f)) != EOF;) v.push_back(c);
    fclose(f);
    return v;
}

static void load_rom(uint16_t *rom, const std::string &path) {
    const auto file = load(path);
    std::vector<uint16_t> words;
    if (path.size() > 4 && path.substr(path.size() - 4) == ".hex") {
        words.assign(1 << 17, 0xffff);
        size_t at = 0;
        char *save, *text = strdup(std::string(file.begin(), file.end()).c_str());
        for (char *line = strtok_r(text, "\n", &save); line; line = strtok_r(nullptr, "\n", &save)) {
            if (line[0] == '/') continue;
            if (line[0] == '@') { at = strtoul(line + 1, nullptr, 16); continue; }
            for (char *p = line, *next; at < words.size(); p = next) {
                const unsigned long v = strtoul(p, &next, 16);
                if (next == p) break;
                words[at++] = v;
            }
        }
        free(text);
    } else
        for (size_t i = 0; i + 1 < file.size(); i += 2) words.push_back(file[i] << 8 | file[i + 1]);
    if (words.size() != 1 << 17 && words.size() != 1 << 18) {
        fprintf(stderr, "%s is neither 256 nor 512 KB\n", path.c_str());
        exit(2);
    }
    for (size_t i = 0; i < 1 << 18; i++) rom[i] = words[i % words.size()];
}

// The part of the frame a monitor shows, with every line twice.
static uint32_t crop(const std::vector<uint16_t> &frame, const std::string &path) {
    constexpr int LEFT = 196, TOP = 26, W = 716, H = 286;
    FILE *f = path.empty() ? nullptr : fopen(path.c_str(), "wb");
    if (f) fprintf(f, "P6\n%d %d\n255\n", W, 2 * H);
    uint32_t crc = ~0u;
    for (int y = 0; y < 2 * H; y++)
        for (int x = 0; x < W; x++) {
            const uint16_t c = frame[(TOP + y / 2) * Amiga::WIDTH + LEFT + x];
            if (f) for (int s = 8; s >= 0; s -= 4) fputc((c >> s & 15) * 17, f);
            crc ^= c;
            for (int i = 0; i < 12; i++) crc = crc >> 1 ^ (crc & 1 ? 0xedb88320 : 0);
        }
    if (f) fclose(f);
    return ~crc;
}

int main(int argc, char **argv) {
    std::string rom, ext, adf, hdf, hdf_out, picture;
    int fast = 0, frames = 0, every = 0; bool ntsc = false, slow = true, second = true, check = false; uint32_t expect = 0;
    for (int i = 1; i < argc; i++) {
        const std::string a = argv[i];
        auto next = [&] { if (++i == argc) { fprintf(stderr, "%s needs a value\n", a.c_str()); exit(2); } return argv[i]; };
        if (a == "--rom") rom = next();
        else if (a == "--ext") ext = next();
        else if (a == "--adf") adf = next();
        else if (a == "--hdf") hdf = next();
        else if (a == "--hdf-out") hdf_out = next();
        else if (a == "--fast") fast = atoi(next());
        else if (a == "--picture") picture = next();
        else if (a == "--frames") frames = atoi(next());
        else if (a == "--every") every = atoi(next());
        else if (a == "--expect") { expect = strtoul(next(), nullptr, 16); check = true; }
        else if (a == "--seed") Amiga::seed = atoi(next());
        else if (a == "--ntsc") ntsc = true;
        else if (a == "--no-slow-ram") slow = false;
        else if (a == "--ecs") Amiga::agnus = Amiga::denise = 1;
        else if (a == "--gayle") Amiga::gayle = true;
        else if (a == "--chip-ram") Amiga::chip_mask = atoi(next()) / 512 - 1;
        else if (a == "--one-drive") second = false;
        else { fprintf(stderr, "unknown option %s\n", a.c_str()); return 2; }
    }
    if (rom.empty()) { fprintf(stderr, "--rom is missing\n"); return 2; }

    const char *name = ntsc ? "NTSC" : "PAL ";
    Amiga a(ntsc, slow);
    a.t->fd_second = second;
    load_rom(a.rom(), rom);
    if (!ext.empty()) { load_rom(a.rom() + (1 << 18), ext); a.t->ext_rom = 1; }
    if (hdf == "noise") {
        Random r(2);
        for (int i = 0; i < 4 << 20; i++) a.hard_disk.push_back(r.next());
    } else if (!hdf.empty()) a.hard_disk = load(hdf);
    const auto before = a.hard_disk;
    a.fit_boards(fast);
    if (adf == "none");
    else if (!adf.empty()) a.disk = load(adf);
    else {                                              // a disk full of noise
        Random r(1);
        for (int i = 0; i < 901120; i++) a.disk.push_back(r.next());
    }
    a.reset();                                          // the processor starts in the new ROM

    // The serial port: a start bit, eight data bits, a stop bit.
    int bit = -1, wait = 0, began = 0; uint8_t byte = 0;
    std::string line;
    a.on_clock = [&] {
        if (bit < 0) { if (!a.t->ser_txd) { bit = 0; wait = 31 * 8 * 3 / 2; } return; }
        if (--wait) return;
        wait = 31 * 8;
        if (bit < 8) byte |= a.t->ser_txd << bit++;
        else {
            if (line.empty()) began = a.frames;
            if (byte == '\n') { printf("%s %4d  %s\n", name, began, line.c_str()); fflush(stdout); line.clear(); }
            else if (byte != '\r') line += byte;
            byte = 0; bit = -1;
        }
    };

    auto report = [&](int offset) { return a.ram()[(0x400 + offset) / 2]; };
    auto key = [&](int code) {
        a.until([&] { return a.t->key_ready; }, 100000);
        a.t->key_code = code & 0x7f; a.t->key_up = code >> 7; a.t->key_valid = 1; a.step(); a.t->key_valid = 0;
    };
    int bad = 0;
    if (frames) {
        while (a.frames < frames) {
            a.next_frame();
            if (every && a.frames % every == 0 && !picture.empty()) {
                const size_t dot = picture.rfind('.');
                crop(a.last_frame, picture.substr(0, dot) + "_" + std::to_string(a.frames) + picture.substr(dot));
            }
        }
    } else {
        auto done = [&] { return report(0) == 0x444f && report(2) == 0x4e45; };
        auto trapped = [&] { return report(0) == 0x5452; };
        while (!done() && !trapped() && a.frames < 600) a.next_frame();
        if (!done()) { printf("%s the diagnostic %s\n", name, trapped() ? "hit an exception" : "never ends"); bad = 1; }
        else if (report(6)) bad = 1;
        else if (a.hard_disk != before || !a.sectors_written != before.empty()) { printf("%s the disk should be written, and stay the same\n", name); bad = 1; }
        else {                                          // mouse right and down, joystick up with fire, a key
            for (int i = 0; i < 40; i++) {
                static const uint8_t quadrature[4] = {0, 1, 3, 2};
                const int q = quadrature[i + 1 & 3];
                a.t->joy0_n = 15 ^ (q & 1 | (q & 1) << 1 | (q >> 1) << 2 | (q >> 1) << 3) & 15;
                a.idle(300);
            }
            a.t->joy1_n = 0xe; a.t->fire1_n = 2;
            key(0x45);
        }
        for (int i = 0; i < 12; i++) a.next_frame();
    }
    const uint32_t crc = crop(a.last_frame, picture);
    printf("%s %4d  picture %08x\n", name, a.frames, crc);
    if (!hdf.empty()) printf("%s %4d  hard disk: %d sectors read, %d written\n", name, a.frames, a.sectors_read, a.sectors_written);
    if (!hdf_out.empty()) {
        FILE *f = fopen(hdf_out.c_str(), "wb");
        if (!f || fwrite(a.hard_disk.data(), 1, a.hard_disk.size(), f) != a.hard_disk.size() || fclose(f)) bad = 1;
    }
    if (check && crc != expect) { printf("%s the picture should be %08x\n", name, expect); bad = 1; }
    return bad;
}
