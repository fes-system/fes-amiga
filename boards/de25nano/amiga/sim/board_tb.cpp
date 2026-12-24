// SPDX-License-Identifier: GPL-3.0-or-later
// The whole board as its host sees it: a mailbox to command it, and memory in
// which its picture and sound arrive.
//
//   board_tb --rom FILE.hex --font FILE [--ntsc] [--plus] [--disk] [--seed N]
//
// The diagnostic ROM goes in through the mailbox and tests the machine from the
// inside. The bench reads the results off the Amiga's screen, moves the
// controls, and looks for them there too. All the while it compares every
// picture and every block of sound in the host's memory with what the machine
// sent. --disk is for a model built with FLOPPY=1, --plus for an A500+.
#include "Vboard_top.h"
#include "verilated.h"
#include <array>
#include <cstdint>
#include <cstdio>
#include <cstdlib>
#include <cstring>
#include <deque>
#include <functional>
#include <map>
#include <random>
#include <string>
#include <vector>

namespace {
[[noreturn]] void fail(const std::string &what) {
    printf("FAILED: %s\n", what.c_str());
    exit(1);
}
void require(bool ok, const std::string &what) { if (!ok) fail(what); }

uint32_t crc32(const uint8_t *p, size_t n) {
    uint32_t crc = ~0u;
    while (n--) {
        crc ^= *p++;
        for (int i = 0; i < 8; i++) crc = crc >> 1 ^ (crc & 1 ? 0xedb88320 : 0);
    }
    return ~crc;
}

// Requests to the mailbox, and register offsets.
enum { IDENTITY = 1, EXECUTION, KEYBOARD, PAD, MEDIA_INFO, MEDIA_BEGIN, MEDIA_CHUNK, MEDIA_DATA, MEDIA_COMMIT,
       MOUSE = 11, SNAPSHOT_INFO, SNAPSHOT_CONTROL, SNAPSHOT_CHUNK, SNAPSHOT_DATA,
       MENU_CONFIGURE = 0x13, MENU_CONTROL, ROM_INFO = 29, ROM_BEGIN, ROM_DATA, ROM_COMMIT };
enum { BAD_ARGUMENT = 3, BAD_STATE = 4 };
enum { GPO = 0x0c, GPI = 0x10, TRANSPORT_FAULT = 0x14 };
enum { W_STATUS = 0x08, W_COMMAND = 0x0c, W_BASE = 0x10, W_BASE_HI = 0x14, W_SPAN = 0x18, W_GENERATION = 0x1c,
       W_GENERATION_HI = 0x20, W_FAULT = 0x24 };

// The host's memory from the granted base. Pictures go round three slots, sound
// round 64.
constexpr uint32_t BASE = 0x80000000, SPAN = 0x10000000, MiB = 1 << 20;
constexpr uint32_t PICTURES = 10 * MiB, SLOT = 2 * MiB, STRIDE = 1600, SOUND = 0x1005000, SOUND_HEAD = SOUND + 0x10000;

// In the SDRAM, in bytes; amiga_board_pkg has the same in halfwords.
constexpr uint32_t RAM = 0, ROM = 0x300000, DISK = 0x400000;

class Board {
public:
    Vboard_top t;
    std::mt19937 random;
    const bool ntsc;
    uint64_t clocks = 0;                      // of the machine
    int pictures = 0, sounds = 0, loud = 0;   // compared so far
    bool all_clocks = true;                   // or only the machine's, and the bus's while it is in use

    Board(bool ntsc, int seed) : random(seed), ntsc(ntsc) {
        t.clk_sys = t.machine_clk = t.pixel_clk = t.reset_n = 0;
        t.computer_read = t.computer_write = t.window_read = t.window_write = 0;
        t.computer_address = t.window_address = 0; t.computer_writedata = t.window_writedata = 0;
        t.win_waitrequest = t.win_writeresponsevalid = 0; t.peek_address = 0;
        t.eval();
        run(8);
        t.reset_n = 1;
        run(16);
    }

    // Time. The three clocks have nothing to do with each other.
    void run(uint64_t machine_clocks) {
        for (const uint64_t end = clocks + machine_clocks; clocks < end;) step(all_clocks, all_clocks);
    }

    // The host's bus.
    uint32_t read(int address) { return access(address, false, 0); }
    void write(int address, uint32_t value) { access(address, true, value); }
    uint32_t window(int address) { return access(address | WINDOW, false, 0); }
    void window(int address, uint32_t value) { access(address | WINDOW, true, value); }
    void grant() {
        for (int i = 0; (window(W_STATUS) & 6) != 6; i++) require(i < 100, "the window never reports held and drained");
        window(W_BASE, BASE); window(W_BASE_HI, 0); window(W_SPAN, SPAN);
        window(W_GENERATION, 1); window(W_GENERATION_HI, 0);
        window(W_COMMAND, 1);
        require((window(W_STATUS) & 9) == 1 && window(W_FAULT) == 0, "the window takes no grant");
        run(16);
    }

    // One request: the answer, and whether it is an error.
    uint32_t request(int opcode, int index, uint32_t argument) {
        toggle_ = !toggle_;
        write(GPO, uint32_t(toggle_) << 31 | opcode << 24 | index << 16 | argument);
        for (int i = 0; i < 20000; i++) {
            const uint32_t v = read(GPI);
            if (v >> 24 == 0xf5 && (v >> 23 & 1) == toggle_) return v & 0x7fffff;
        }
        fail("the mailbox doesn't answer request " + std::to_string(opcode));
    }
    uint16_t ask(int opcode, int index = 0, uint32_t argument = 0) {
        const uint32_t v = request(opcode, index, argument);
        if (v >> 22 & 1)
            fail("request " + std::to_string(opcode) + ", " + std::to_string(index) + ", " + std::to_string(argument) +
                 " gets error " + std::to_string(v & 0xffff));
        return v;
    }
    void refuses(int error, int opcode, int index, uint32_t argument, const char *what) {
        require(request(opcode, index, argument) == (0x400000u | error), std::string("the mailbox should refuse ") + what);
    }

    // The Amiga's memory, in bytes.
    uint16_t peek(uint32_t address) { t.peek_address = address / 2; t.eval(); return t.peek_data; }

    // The machine is held: what comes next is a first picture again.
    void restart() { last_picture_ = last_sound_ = 0; }

private:
    static constexpr int WINDOW = 0x100;
    static constexpr size_t RING = 1 << 20;
    bool toggle_ = false;
    uint64_t next_[3] = {0, 0, 0};            // the next edge of each clock, in ps
    uint8_t wait_[2] = {0, 0};

    std::vector<uint8_t> memory_ = std::vector<uint8_t>(32 * MiB);
    uint32_t at_ = 0;                         // the burst that is coming in
    int beats_ = 0, stall_ = 0;
    std::deque<uint64_t> answers_;

    std::vector<uint16_t> sent_ = std::vector<uint16_t>(RING);      // the machine's pixels
    uint64_t pixels_ = 0, line_start_[512] = {};
    std::vector<uint32_t> heard_ = std::vector<uint32_t>(RING);     // and its sound, clock by clock
    uint32_t last_picture_ = 0, last_sound_ = 0;

    // The next clock edge. Returns true if clk_sys has risen.
    bool step(bool bus, bool hdmi) {
        const uint64_t half[3] = {ntsc ? 17460u : 17621u, 5000, 6734};
        if (!bus) next_[1] = next_[0];                                  // a clock that stands still
        if (!hdmi) next_[2] = next_[0];
        int c = 0;
        if (bus && next_[1] < next_[c]) c = 1;
        if (hdmi && next_[2] < next_[c]) c = 2;
        next_[c] += half[c];
        if (c == 0) {
            if (t.machine_clk) { t.machine_clk = 0; t.eval(); } else machine_clock();
            return false;
        }
        if (c == 2) { t.pixel_clk = !t.pixel_clk; t.eval(); return false; }
        wait_[0] = t.computer_waitrequest; wait_[1] = t.window_waitrequest;
        t.clk_sys = !t.clk_sys; t.eval();
        return t.clk_sys;
    }
    void bus_clock() { while (!step(true, all_clocks)) {} }

    uint32_t access(int address, bool write, uint32_t value) {
        const bool w = address & WINDOW;
        CData &rd = w ? t.window_read : t.computer_read, &wr = w ? t.window_write : t.computer_write;
        if (w) { t.window_address = address & 63; t.window_writedata = value; }
        else { t.computer_address = address & 31; t.computer_writedata = value; }
        (write ? wr : rd) = 1;
        int i = 0;
        do { bus_clock(); require(++i < 100, "a register access stalls"); } while (wait_[w]);
        rd = wr = 0;
        auto answered = [&] {
            return write ? (w ? t.window_writeresponsevalid : t.computer_writeresponsevalid)
                         : (w ? t.window_readdatavalid : t.computer_readdatavalid);
        };
        for (i = 0; !answered(); i++) { require(i < 100, "a register access gets no answer"); bus_clock(); }
        require((w ? t.window_response : t.computer_response) == 0, "a register access gets a bus error");
        return w ? t.window_readdata : t.computer_readdata;
    }

    // A rising edge of the machine's clock: note what the machine sends, and play
    // the host's memory, which often keeps a write waiting.
    void machine_clock() {
        if (t.pixel) {
            if (t.video_x == 0) line_start_[t.video_y] = pixels_;
            sent_[pixels_++ % RING] = t.rgb;
        }
        heard_[clocks % RING] = uint32_t(uint16_t(t.audio_right)) << 16 | uint16_t(t.audio_left);
        const bool taken = t.reset_n && t.win_write && !t.win_waitrequest;
        uint32_t address = 0;
        if (taken) {
            if (!beats_) { at_ = t.win_address; beats_ = t.win_burstcount; }
            address = at_ - BASE;
            require(at_ >= BASE && address + 16 <= memory_.size(), "a write outside the window");
            for (int i = 0; i < 16; i++)
                if (t.win_byteenable >> i & 1) memory_[address + i] = t.win_writedata[i / 4] >> i % 4 * 8;
            at_ += 16;
            if (!--beats_) answers_.push_back(clocks + 4 + random() % 40);
        }
        require(!t.win_read, "a read from the window");
        t.machine_clk = 1; t.eval();
        clocks++;
        t.win_writeresponsevalid = !answers_.empty() && answers_.front() <= clocks;
        if (t.win_writeresponsevalid) answers_.pop_front();
        if (stall_) stall_--;
        else if (random() % 2000 == 0) stall_ = 300;
        t.win_waitrequest = stall_ || random() % 2;
        if (!taken) return;
        const uint32_t in_slot = (address - PICTURES) % SLOT;
        if (address >= PICTURES && address < PICTURES + 3 * SLOT && in_slot == SLOT - 64 && word(address)) picture(address - in_slot);
        if (address == SOUND_HEAD) sound(word(address));
    }
    uint32_t word(uint32_t at) const { uint32_t v; memcpy(&v, &memory_[at], 4); return v; }
    uint16_t half(uint32_t at) const { uint16_t v; memcpy(&v, &memory_[at], 2); return v; }

    // A picture is complete: its number, its size and every pixel. The machine is
    // still in the lines below it.
    void picture(uint32_t slot) {
        const int width = ntsc ? 752 : 736, height = ntsc ? 240 : 286, left = ntsc ? 212 : 214, top = ntsc ? 21 : 26;
        const uint32_t end = slot + SLOT, number = word(end - 64);
        const std::string name = "picture " + std::to_string(number);
        require(last_picture_ == 0 || number == last_picture_ + 1, name + " follows " + std::to_string(last_picture_));
        last_picture_ = number;
        require(word(end - 60) == uint32_t(height << 16 | width), name + " has the wrong size");
        require(word(end - 24) == number && word(end - 20) == 0x36355646, name + " has the wrong format");
        for (int y = 0; y < height; y++)
            for (int x = 0; x < width; x++) {
                const uint16_t c = sent_[(line_start_[top + y] + left + x) % RING], r = c >> 8, g = c >> 4 & 15, b = c & 15;
                const uint16_t want = r << 12 | r >> 3 << 11 | g << 7 | g >> 2 << 5 | b << 1 | b >> 3;
                const uint16_t got = half(slot + y * STRIDE + x * 2);
                if (got != want) {
                    char at[80];
                    snprintf(at, sizeof at, " is %04x at (%d, %d) and should be %04x", got, x, y, want);
                    fail(name + at);
                }
            }
        pictures++;
    }

    // 128 pairs of samples at 48 kHz, with the machine clock of the first.
    void sound(uint32_t number) {
        const uint32_t at = SOUND + (number - 1) % 64 * 1024;
        const std::string name = "sound block " + std::to_string(number);
        require(number == last_sound_ + 1, name + " follows " + std::to_string(last_sound_));
        last_sound_ = number;
        require(word(at) == number && word(at + 4) == 0x324d4350 && word(at + 16) == 0 && word(at + 20) == 48000 &&
                word(at + 28) == 2, name + " has a wrong header");
        require(word(at + 24) == crc32(&memory_[at + 64], 512), name + " has a wrong checksum");
        const uint64_t first = word(at + 8) | uint64_t(word(at + 12)) << 32;
        bool any = false;
        for (int i = 0; i < 128; i++) {
            const uint64_t clock = first + (ntsc ? i * 13125ull / 22 : i * 28375ull / 48);
            const uint32_t got = word(at + 64 + 4 * i);
            require(got == heard_[clock % RING] || got == heard_[(clock + 1) % RING], name + " differs at sample " + std::to_string(i));
            any |= got != 0;
        }
        sounds++; loud += any;
    }
};

std::vector<uint8_t> load_hex(const std::string &path) {
    FILE *f = fopen(path.c_str(), "r");
    require(f, "cannot open " + path);
    std::vector<uint8_t> rom(256 * 1024, 0xff);
    char text[256];
    for (size_t at = 0; fgets(text, sizeof text, f);) {
        if (text[0] == '/') continue;
        if (text[0] == '@') { at = strtoul(text + 1, nullptr, 16) * 2; continue; }
        for (char *p = text, *next; at < rom.size(); p = next) {
            const unsigned long v = strtoul(p, &next, 16);
            if (next == p) break;
            rom[at++] = v >> 8; rom[at++] = v;
        }
    }
    fclose(f);
    return rom;
}

// The text on the diagnostic's screen, by its own font.
class Screen {
public:
    Screen(Board &b, const std::string &path) : b_(b) {
        FILE *f = fopen(path.c_str(), "r");
        require(f, "cannot open " + path);
        char line[256];
        for (int code = 32; fgets(line, sizeof line, f);) {
            std::array<uint8_t, 8> glyph{};
            int n = 0;
            strtok(line, " \n");
            for (char *cell; (cell = strtok(nullptr, " \n")) && strspn(cell, ".#") == strlen(cell) && n < 8; n++) {
                int bits = 0;
                const int size = strlen(cell);
                for (int i = 0; i < size; i++) bits |= (cell[i] == '#') << (7 - i);
                glyph[n] = size == 5 ? bits | bits >> 1 : bits;             // as mkfont.py does it
            }
            if (n == 8) glyphs_.emplace(glyph, code++);
        }
        fclose(f);
        require(glyphs_.size() == 95, "the font has " + std::to_string(glyphs_.size()) + " characters");
    }
    std::string line(int y) {
        std::string s;
        for (int x = 0; x < 80; x++) {
            std::array<uint8_t, 8> glyph;
            for (int i = 0; i < 8; i++) glyph[i] = byte(y * 640 + x + 80 * i) | byte(PLANE + y * 640 + x + 80 * i);
            const auto g = glyphs_.find(glyph);
            s += g == glyphs_.end() ? '?' : g->second;
        }
        return s;
    }
    void print() {
        for (int y = 0; y < 16; y++) {
            const std::string s = line(y);
            printf("  | %s\n", s.substr(0, s.find_last_not_of(' ') + 1).c_str());
        }
    }
    // Waits up to 20 frames for a text in a line.
    void expect(int y, int x, const std::string &text) {
        for (int i = 0; i < 20; i++) {
            if (line(y).substr(x, text.size()) == text) return;
            b_.run(567504);
        }
        print();
        fail("the screen doesn't show \"" + text + "\"");
    }

private:
    static constexpr uint32_t TEXT = 0x10000, PLANE = 0x2800;              // main.c
    Board &b_;
    std::map<std::array<uint8_t, 8>, char> glyphs_;
    uint8_t byte(uint32_t at) { const uint16_t v = b_.peek(RAM + TEXT + at); return at & 1 ? v : v >> 8; }
};
}  // namespace

int main(int argc, char **argv) {
    std::string rom_path, font;
    bool ntsc = false, plus = false, disk = false;
    int seed = 1;
    for (int i = 1; i < argc; i++) {
        const std::string a = argv[i];
        if (a == "--ntsc") ntsc = true;
        else if (a == "--plus") plus = true;
        else if (a == "--disk") disk = true;
        else if (a == "--rom" && i + 1 < argc) rom_path = argv[++i];
        else if (a == "--font" && i + 1 < argc) font = argv[++i];
        else if (a == "--seed" && i + 1 < argc) seed = atoi(argv[++i]);
        else fail("unknown option " + a);
    }
    setvbuf(stdout, nullptr, _IOLBF, 0);
    Verilated::randReset(2);
    Verilated::randSeed(seed);
    Board b(ntsc, seed);
    Screen screen(b, font);
    const int frame = ntsc ? 4 * 227.5 * 2 * 262.5 : 4 * 227 * 2 * 312.5;     // clocks

    // Who is there?
    b.grant();
    require(b.ask(IDENTITY, 0) == 0x4546 && b.ask(IDENTITY, 1) == 0x3153, "the mailbox isn't a FES computer");
    for (int i = 0; i < 8; i++)                          // bytes 00, 11, 22 and so on, the first one low
        require(b.ask(IDENTITY, 8 + i) == 0x1100 + 0x2222 * i, "the build's identity is wrong");
    const int capabilities = b.ask(IDENTITY, 7);
    printf("Capabilities %04x\n", capabilities);
    // Video, keyboard, pads and sound; mouse; memory window and session display. The disk's two are borrowed.
    require(capabilities == (disk ? 0x338f : 0x310f), "the capabilities are wrong");
    require(b.ask(ROM_INFO, 0) == 0 && b.ask(ROM_INFO, 1) == (plus ? 8 : 4) && b.ask(ROM_INFO, 2) == 0, "it should want another size of ROM");
    b.refuses(BAD_STATE, EXECUTION, 0, 1, "to start without a ROM");
    b.refuses(BAD_STATE, MENU_CONTROL, 1, 1, "the screen to the CPU while the display is quiet");
    b.refuses(BAD_ARGUMENT, MENU_CONTROL, 1, 9, "an unknown screen mode");

    // The ROM, in byte pairs with the first in the low half. The 68000 is big-endian.
    auto rom = load_hex(rom_path);
    if (plus) rom.insert(rom.end(), rom.begin(), rom.begin() + 256 * 1024);     // twice in 512 KB
    auto header = [&](int opcode, uint32_t size, uint32_t crc) {
        b.ask(opcode, 0, size & 0xffff); b.ask(opcode, 1, size >> 16);
        b.ask(opcode, 2, crc & 0xffff); b.ask(opcode, 3, crc >> 16);
    };
    b.all_clocks = false;
    uint64_t from = b.clocks;
    header(ROM_BEGIN, rom.size(), crc32(rom.data(), rom.size()));
    for (size_t i = 0; i < rom.size(); i += 2) b.ask(ROM_DATA, i / 2 & 0xff, rom[i] | rom[i + 1] << 8);
    b.ask(ROM_COMMIT);
    require(b.ask(ROM_INFO, 2) == 2, "the ROM is not accepted");
    for (size_t i = 0; i < rom.size(); i += 2)
        require(b.peek(ROM + i) == (rom[i] << 8 | rom[i + 1]), "the ROM differs in SDRAM at " + std::to_string(i));
    printf("ROM: %zu KB in %.0f ms\n", rom.size() / 1024, (b.clocks - from) * 35.2e-6);

    // A disk in AmigaDOS format, with noise in its sectors.
    std::vector<uint8_t> adf(disk ? 901120 : 0);
    if (disk) {
        for (auto &v : adf) v = b.random();
        from = b.clocks;
        header(MEDIA_BEGIN, adf.size(), crc32(adf.data(), adf.size()));
        for (size_t at = 0; at < adf.size(); at += 512) {
            b.ask(MEDIA_CHUNK, 0, at & 0xffff); b.ask(MEDIA_CHUNK, 1, at >> 16); b.ask(MEDIA_CHUNK, 2, 512);
            for (int i = 0; i < 512; i += 2) b.ask(MEDIA_DATA, i / 2, adf[at + i] | adf[at + i + 1] << 8);
        }
        b.ask(MEDIA_COMMIT);
        require(b.ask(MEDIA_INFO, 5) == 3, "the disk is not accepted");
        for (size_t i = 0; i < adf.size(); i += 2)
            require(b.peek(DISK + i) == (adf[i] << 8 | adf[i + 1]), "the disk differs in SDRAM at " + std::to_string(i));
        printf("Disk: 880 KB in %.0f ms\n", (b.clocks - from) * 35.2e-6);
    }
    require(b.t.exec_reset && b.pictures == 0, "the machine should be held until its release");

    // Run, at first with all clocks.
    b.all_clocks = true;
    from = b.clocks;
    b.ask(EXECUTION, 0, 1);
    b.ask(MENU_CONFIGURE, 0, 1); b.ask(MENU_CONTROL, 0, 1);
    b.run(32);
    for (int mode : {1, 3, 5, 7, 0}) require(b.ask(MENU_CONTROL, 1, mode) == 0, "the CPU can't have the screen");
    b.run(3 * frame);
    require(!b.t.exec_reset && b.pictures >= 2, "no picture after three frames");
    b.all_clocks = false;
    auto report = [&](int offset) { return b.peek(RAM + 0x400 + offset); };
    auto done = [&] { return report(0) == 0x444f && report(2) == 0x4e45; };
    while (!done() && report(0) != 0x5452 && b.clocks - from < 400ull * frame) b.run(frame / 4);
    screen.print();
    require(done(), "the diagnostic doesn't come to its end");
    printf("The tests took %.2f s of the machine's time\n", (b.clocks - from) * 35.2e-9);
    require(report(4) == 16 && report(6) == 0, "tests failed");
    for (int i = 0; i < 16; i++) {
        const int result = b.peek(RAM + 0x408 + i) >> (i & 1 ? 0 : 8) & 0xff;
        const bool absent = (i == 15 && !disk) || (i == 2 && plus);                 // no disk, no slow RAM
        require(result == (absent ? 2 : 1), "result of test " + std::to_string(i));
    }

    // The controls: Esc, the mouse with its left button, and both pads. The mouse
    // moves by fours, because port 1 shows its counters' low bits as directions.
    screen.expect(13, 1, "Mouse 0,0");
    b.ask(KEYBOARD, 2, 1 << 9); screen.expect(13, 60, "45 down");
    b.ask(KEYBOARD, 2, 0);      screen.expect(13, 60, "45 up");
    b.ask(MOUSE, 1, 12 << 8 | 24);
    screen.expect(13, 7, "24,12 "); screen.expect(13, 24, "---- 1-");
    b.ask(MOUSE, 0, uint8_t(-4) << 8 | uint8_t(-8));
    screen.expect(13, 7, "16,8 "); screen.expect(13, 24, "---- --");
    b.ask(PAD, 0, 0x19); screen.expect(13, 41, "U--R 1-");
    b.ask(PAD, 0, 0x22); screen.expect(13, 41, "-D-- -2");
    b.ask(PAD, 1, 0x14); screen.expect(13, 24, "--L- 1-");
    b.ask(PAD, 0, 0); b.ask(PAD, 1, 0); screen.expect(13, 24, "---- --"); screen.expect(13, 41, "---- --");
    require(b.loud > 10, "the tune at the end is silent");

    // The disk's way back to the host.
    if (disk) {
        b.ask(SNAPSHOT_CONTROL, 0, 0);
        require((b.ask(SNAPSHOT_INFO, 0) & 15) == 5, "the disk should be ready, frozen and clean");
        for (size_t at = 0; at < 64 * 512; at += 512) {
            b.ask(SNAPSHOT_CHUNK, 0, at & 0xffff); b.ask(SNAPSHOT_CHUNK, 1, at >> 16); b.ask(SNAPSHOT_CHUNK, 2, 512);
            for (int i = 0; i < 512; i += 2)
                require(b.ask(SNAPSHOT_DATA, i / 2) == (adf[at + i] | adf[at + i + 1] << 8), "the disk comes back changed");
        }
        b.ask(SNAPSHOT_CONTROL, 0, 1);
    }

    // A hold, for which the display has to be quiet, stops the machine and keeps the
    // ROM; a release starts it again.
    b.all_clocks = true;
    b.refuses(BAD_STATE, EXECUTION, 0, 0, "a hold while the display is on");
    b.ask(MENU_CONTROL, 0, 0);
    b.all_clocks = false;
    const int before = b.pictures;
    b.ask(EXECUTION, 0, 0);
    b.run(3 * frame);
    require(b.t.exec_reset && b.pictures <= before + 1, "a hold should stop the pictures");
    require(b.ask(ROM_INFO, 2) == 2, "a hold should keep the ROM");
    b.restart();
    b.ask(EXECUTION, 0, 1);
    b.run(12 * frame);
    require(b.pictures >= before + 10 && !done(), "the machine should start again");

    require(b.window(W_FAULT) == 0 && b.read(TRANSPORT_FAULT) == 0, "the shell reports a fault");
    require(b.t.violations == 0, "the SDRAM saw broken timing rules");
    printf("%s board: ok. %d pictures and %d sound blocks arrived as the machine sent them\n", ntsc ? "NTSC" : "PAL",
           b.pictures, b.sounds);
    b.t.final();
    return 0;
}
