// SPDX-License-Identifier: GPL-3.0-or-later
// The whole board as its host sees it: a mailbox to command it, and memory in
// which its picture and sound arrive.
//
//   board_tb --rom FILE.hex --font FILE [--ntsc] [--plus | --a600 | --a1200 | --card | --a4000 | --fast | --next | --cd32] [--seed N]
//
// The diagnostic ROM goes in through the mailbox and tests the machine from the
// inside. The bench reads the results off the Amiga's screen, moves the
// controls, and looks for them there too. All the while it compares every
// picture and every block of sound in the host's memory with what the machine
// sent. The hard disk is served from a sector page, as fes's runtime does it.
// --ntsc runs it in NTSC; either way the host changes the standard on the way, and at the end the machine starts
// in the other one. --plus is for an A500+.
// An A600 has no slow RAM either, and its hard disk is behind Gayle. An A1200 is
// like it, but with a 68EC020, and with a clock of its own for the SDRAM. An A4000
// is an A1200 with the 68030 card to the bench: the diagnostic knows the difference. A CD32 is an
// A1200 with twice the ROM and a CD, whose contents the bench tells it, and without disks.
// Its save memory comes from the host, and goes back after a small program has written to it.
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
enum { IDENTITY = 1, EXECUTION, KEYBOARD, PAD, MOUSE = 11, DISK_INFO = 16, DISK_CONTROL, MENU_CONFIGURE = 0x13,
       MENU_CONTROL, DISK_COMMIT = 22, DATA_CONTROL = 24, DATA_READ, DATA_WRITE, DATA_INFO, ROM_INFO = 29, ROM_BEGIN, ROM_DATA, ROM_COMMIT };
enum { DISK_PREPARE = 0, DISK_COMMIT_NOW, DISK_EJECT, DISK_FREEZE, DISK_RESUME, DISK_SAVED };
enum { DATA_FREEZE = 0, DATA_BEGIN, DATA_COMMIT, DATA_RESUME };
enum { BAD_ARGUMENT = 3, BAD_STATE = 4 };
enum { GPO = 0x0c, GPI = 0x10, TRANSPORT_FAULT = 0x14 };
enum { W_STATUS = 0x08, W_COMMAND = 0x0c, W_BASE = 0x10, W_BASE_HI = 0x14, W_SPAN = 0x18, W_GENERATION = 0x1c,
       W_GENERATION_HI = 0x20, W_FAULT = 0x24 };

// The host's memory from the granted base. Pictures go round three slots, sound
// round 64. The floppies' images and the hard disk's page are where fes keeps
// them for its other machines.
constexpr uint32_t BASE = 0x80000000, SPAN = 0x10000000, MiB = 1 << 20;
constexpr uint32_t PICTURES = 10 * MiB, SLOT = 2 * MiB, STRIDE = 1600, SOUND = 0x1005000, SOUND_HEAD = SOUND + 0x10000,
                   FLOPPY = 24 * MiB, CD = 32 * MiB, PAGE = 128 * MiB, SECTOR = PAGE + 0x1000,
                   SAVES = 48 * MiB, GRAPHICS = 129 * MiB;

// In the SDRAM, in bytes; amiga_board_pkg has the same in halfwords.
constexpr uint32_t RAM = 0, ROM = 0x300000;

class Board {
public:
    Vboard_top t;
    std::mt19937 random;
    bool ntsc = false;                        // the standard that the host has asked for
    const bool a1200, fast;
    uint64_t clocks = 0;                      // of the machine
    int own_pictures = 0;                     // the graphics board's
    bool listen = false;
    std::vector<uint32_t> tones;              // the pairs of samples that the machine sent, each once
    int pictures = 0, sounds = 0, loud = 0;   // compared so far
    std::vector<uint8_t> hard_disk;           // the image behind the page
    int sectors_read = 0, sectors_written = 0;
    bool cd = false;                          // the runtime has a disc of one track
    int tables = 0;                           // how often its contents were asked for
    bool all_clocks = true;                   // or only the machine's, and the bus's while it is in use

    Board(bool a1200, bool fast, int seed) : random(seed), a1200(a1200), fast(fast) {
        t.clk_sys = t.machine_clk = t.mem_clk = t.cpu_clk = t.pixel_clk = t.reset_n = 0;
        t.computer_read = t.computer_write = t.window_read = t.window_write = 0;
        t.computer_address = t.window_address = 0; t.computer_writedata = t.window_writedata = 0;
        t.win_waitrequest = t.win_readdatavalid = t.win_writeresponsevalid = 0; t.peek_address = 0; t.survey = 0;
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
    // After a hold, what was under way still goes out. A copy of the save memory takes
    // the longest, about 0.1 ms; this waits 0.4 ms, at about 10 ns for a read.
    void drain() { for (int i = 0; (window(W_STATUS) & 6) != 6; i++) require(i < 40000, "the window doesn't drain"); }

    // One request: the answer, and whether it is an error.
    uint32_t request(int opcode, int index, uint32_t argument) {
        toggle_ = !toggle_;
        write(GPO, uint32_t(toggle_) << 31 | opcode << 24 | index << 16 | argument);
        for (int i = 0; i < 200000; i++) {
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

    uint8_t *memory(uint32_t at) { return &memory_[at]; }

    // A control record of the save memory; 0 until it is written.
    uint32_t save(uint32_t at) const { return word(SAVES + at) == 0x4d564153 ? word(SAVES + at + 4) : 0; }

    // The host's option, for which the machine has to be held. The answer comes when the clocks are right.
    void standard(bool wanted) {
        ask(DATA_CONTROL, 0, DATA_BEGIN);
        for (int i = 0; i < 4; i++) ask(DATA_WRITE, i, i ? 0 : wanted);
        const bool all = all_clocks;
        all_clocks = true;
        ask(DATA_CONTROL, 0, DATA_COMMIT);
        all_clocks = all;
        ntsc = wanted;
        check_standard();
    }
    void check_standard() {
        const double hz = 1e15 / t.pll_fs, want = a1200 ? (ntsc ? 28645833.3 : 28373015.9) : ntsc ? 28636363.6 : 28375000.0;
        require(t.ntsc == ntsc && hz > want * 0.999999 && hz < want * 1.000001 && (!a1200 || t.pll_mem == 3) && (!fast || t.pll_cpu == 6),
                "the clocks are not the standard's: " + std::to_string(hz) + " Hz");
    }
    int frame() const { return ntsc ? 4 * 227.5 * 2 * 262.5 : 4 * 227 * 2 * 312.5; }     // clocks

    // How many halfwords of the machine's RAM are not zero, the card's included.
    int used() { t.survey = !t.survey; t.eval(); return t.used; }

    // Puts a disk into a unit; its image is where it belongs already.
    void insert(int unit, const std::vector<uint16_t> &words) {
        ask(DISK_CONTROL, unit, DISK_PREPARE);
        if (unit == 0) { std::fill_n(memory(PAGE), 0x2000, 0); served_ = 0; }
        for (int i = 0; i < 8; i++) ask(DISK_COMMIT, unit * 8 + i, words[i]);
        ask(DISK_CONTROL, unit, DISK_COMMIT_NOW);
        for (int i = 0; ask(DISK_INFO, unit * 8 + 5) == 4; i++) { require(i < 1000, "a disk is never verified"); run(20000); }
        require(ask(DISK_INFO, unit * 8 + 5) == 3, "disk " + std::to_string(unit) + " is not accepted");
    }

    // The machine is held: what comes next is a first picture again.
    void restart() { last_picture_ = last_sound_ = 0; }

private:
    static constexpr int WINDOW = 0x100;
    static constexpr size_t RING = 1 << 20;
    bool toggle_ = false;
    int sixth_ = 5;
    uint64_t next_[3] = {0, 0, 0};            // the next edge of each clock, in ps
    uint8_t wait_[2] = {0, 0};

    std::vector<uint8_t> memory_ = std::vector<uint8_t>(SPAN);
    uint32_t at_ = 0;                         // the burst that is coming in
    int beats_ = 0, stall_ = 0;
    std::deque<uint64_t> answers_;
    std::deque<std::pair<uint64_t, uint32_t>> reads_;
    uint32_t served_ = 0;                     // the last request for a sector

    // The runtime's server for the hard disk; it takes its time to look.
    void serve() {
        const uint32_t asked = word(CD + 0x200);
        if (cd && clocks % 3000 == 0 && asked != served_) {
            served_ = asked;
            static const uint8_t packet[12] = {0x43, 2, 0, 0, 0, 0, 0, 3, 0x24},
                                 table[20] = {0, 18, 1, 1, 0, 0x14, 1, 0, 0, 0, 2, 0, 0, 0x14, 0xaa, 0, 0, 1, 2, 3};
            require(!memcmp(memory(CD + 0x208), packet, 12), "the disc's table is asked for in a wrong way");
            const uint32_t produced[2] = {20, asked}, answer[4] = {asked, 1, 20, 0};
            memcpy(memory(CD + 0x10000), table, 20); memcpy(memory(CD + 0x2c0), produced, 8); memcpy(memory(CD + 0x280), answer, 16);
            tables++;
        }
        if (hard_disk.empty() || clocks % 3000) return;
        const uint32_t number = word(PAGE), what = word(PAGE + 4), at = (what >> 4) * 512;
        if (!number || number == served_) return;
        served_ = number;
        const bool bad = at + 512 > hard_disk.size();
        if (!bad && what & 1) { memcpy(&hard_disk[at], &memory_[SECTOR], 512); sectors_written++; }
        else if (!bad) { memcpy(&memory_[SECTOR], &hard_disk[at], 512); sectors_read++; }
        const uint32_t answer[2] = {number, bad ? 2u : 0u};
        memcpy(&memory_[PAGE + 8], answer, 8);
    }

    std::vector<uint32_t> sent_ = std::vector<uint32_t>(2 * RING);  // the machine's pixels, two clocks each
    uint64_t pixels_ = 0, line_start_[512] = {};
    std::vector<uint32_t> heard_ = std::vector<uint32_t>(RING);     // and its sound, clock by clock
    // The clocks in a sample, as a fraction (fes_de25_amiga_standard).
    uint64_t rate(int i) const {
        return i ? a1200 ? (ntsc ? 85 : 67) : ntsc ? 22 : 48 : a1200 ? (ntsc ? 50727 : 39604) : ntsc ? 13125 : 28375;
    }
    uint32_t last_picture_ = 0, last_sound_ = 0;

    // The next clock edge. Returns true if clk_sys has risen.
    bool step(bool bus, bool hdmi) {
        // An A1200's clocks come from one PLL: three of mem_clk in one of machine_clk. sixth_ counts half clocks of mem_clk,
        // or of cpu_clk with the fast 680x0.
        // Without a lock the clocks are too fast, too slow or none.
        const uint64_t period = t.pll_fs ? t.pll_fs / 1000 : random() % 20 ? 1000 + random() % 50000 : 2000000;
        const uint64_t half[3] = {period / (fast ? 12 : a1200 ? 6 : 2), 5000, 6734};
        if (!bus) next_[1] = next_[0];                                  // a clock that stands still
        if (!hdmi) next_[2] = next_[0];
        int c = 0;
        if (bus && next_[1] < next_[c]) c = 1;
        if (hdmi && next_[2] < next_[c]) c = 2;
        next_[c] += half[c];
        if (c == 0) {
            if (fast) {                                                  // the fast 680x0's: six of them
                sixth_ = (sixth_ + 1) % 12;
                t.mem_clk = sixth_ % 4 < 2;
                t.cpu_clk = sixth_ % 2 == 0;
                if (sixth_ == 6) t.machine_clk = 0;
                if (sixth_ == 0) machine_clock(); else t.eval();
            } else if (a1200) {
                sixth_ = (sixth_ + 1) % 6;
                t.mem_clk = sixth_ % 2 == 0;
                t.cpu_clk = sixth_ % 3 == 0;                             // the 68030 card's: two of them
                if (sixth_ == 3) t.machine_clk = 0;
                if (sixth_ == 0) machine_clock(); else t.eval();
            } else if (t.machine_clk) { t.machine_clk = 0; t.eval(); } else machine_clock();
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
            if (t.video_x == 0 && !t.half) line_start_[t.video_y] = pixels_;
            sent_[pixels_ % RING * 2 + t.half] = t.rgb;
            pixels_ += t.half;
        }
        if (listen && uint16_t(t.audio_left) && (tones.empty() || tones.back() != (uint32_t(uint16_t(t.audio_left)) << 16 | uint16_t(t.audio_right))))
            tones.push_back(uint32_t(uint16_t(t.audio_left)) << 16 | uint16_t(t.audio_right));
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
        if (t.reset_n && t.win_read && !t.win_waitrequest) {
            require(!beats_ && t.win_burstcount && t.win_address >= BASE &&
                    t.win_address - BASE + 16 * t.win_burstcount <= memory_.size(), "a read outside the window");
            const uint64_t when = clocks + 5 + random() % 60;
            for (int i = 0; i < t.win_burstcount; i++) reads_.push_back({when + i, t.win_address - BASE + 16 * i});
        }
        serve();
        t.machine_clk = 1; t.eval();
        clocks++;
        t.win_writeresponsevalid = !answers_.empty() && answers_.front() <= clocks;
        if (t.win_writeresponsevalid) answers_.pop_front();
        t.win_readdatavalid = !reads_.empty() && reads_.front().first <= clocks;
        if (t.win_readdatavalid) { memcpy(&t.win_readdata, &memory_[reads_.front().second], 16); reads_.pop_front(); }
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
        if (word(end - 48) == 0x31445646) {                               // the graphics board's, which is elsewhere
            require(number == last_picture_ + 1 && word(end - 16) == GRAPHICS + 0x100000 && word(end - 12) == 5120 &&
                    word(end - 8) == (720 << 16 | 1280), name + " of the graphics board is wrong");
            last_picture_ = number; own_pictures++;
            return;
        }
        require(last_picture_ == 0 || number == last_picture_ + 1, name + " follows " + std::to_string(last_picture_));
        last_picture_ = number;
        require(word(end - 60) == uint32_t(height << 16 | width), name + " has the wrong size");
        require(word(end - 24) == number && word(end - 20) == 0x36355646, name + " has the wrong format");
        for (int y = 0; y < height; y++)
            for (int x = 0; x < width; x++) {
                // The mean of the pixel's two clocks, in 5, 6 and 5 bits.
                const uint32_t *c = &sent_[(line_start_[top + y] + left + x) % RING * 2];
                auto mean = [&](int low, int bits) { const int m = (1 << bits) - 1; return ((c[0] >> low & m) + (c[1] >> low & m)) / 2; };
                const uint16_t want = mean(19, 5) << 11 | mean(10, 6) << 5 | mean(3, 5);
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
            const uint64_t clock = first + (i * rate(0) / rate(1));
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

// A ROM that writes a page to the CD32's save memory, by Akiko's register for the two lines.
std::vector<uint8_t> save_rom(int page, const uint8_t *bytes) {
    std::vector<uint32_t> lines;
    int data = 1;
    auto set = [&](int clock, int d) { data = d; lines.push_back(uint32_t(clock) << 31 | uint32_t(d) << 30 | 0xc000); };
    auto bit = [&](int d) { set(0, data); set(0, d); set(1, d); };
    auto byte = [&](int v) { for (int i = 7; i >= 0; i--) bit(v >> i & 1); bit(1); };
    set(1, 1); set(1, 0);                                                  // the start
    byte(0xa0 | page >> 4 << 1); byte(page << 4 & 0xff);
    for (int i = 0; i < 16; i++) byte(bytes[i]);
    bit(0); set(1, 1);                                                     // the stop
    std::vector<uint8_t> rom(1 << 20, 0xff);
    size_t at = 0;
    auto word = [&](uint32_t v) { rom[at++] = v >> 8; rom[at++] = v; };
    for (uint32_t v : {0x0000u, 0x4000u, 0x00f8u, 0x0008u,                 // stack and start
                       0x41f9u, 0x00b8u, 0x0030u,                          // lea     $b80030,a0
                       0x43f9u, 0x00f8u, 0x0100u,                          // lea     $f80100,a1
                       0x303cu, uint32_t(lines.size() - 1),                // move.w  #count-1,d0
                       0x2099u, 0x51c8u, 0xfffcu,                          // 1: move.l (a1)+,(a0); dbra d0,1b
                       0x60feu}) word(v);                                  // 2: bra.s  2b
    at = 0x100;
    for (uint32_t v : lines) { word(v >> 16); word(v & 0xffff); }
    return rom;
}

// A program for the AmigaNext: it gives both Zorro III boards their addresses, 40000000 and 48000000, notes on the
// second, the graphics board, what the boards said of themselves, reads that back and writes it again 256 bytes on, fills a
// picture, copies the notes into it, shows it, waits for the blitter and leaves a mark at 200. While the blitter fills it
// starts the sound part, writes 600 pairs, and notes at 204 that part's version, its status and INTREQ before them and its
// status after them.
std::vector<uint8_t> graphics_rom() {
    static const uint16_t program[] = {0x0000, 0x4000, 0x00f8, 0x0008,       // stack and start
        0x45f9, 0xff00, 0x0000, 0x142a, 0x0100, 0x357c, 0x4000, 0x0044, 0x1612, 0x182a, 0x0100, 0x1a2a, 0x0004,
        0x1c2a, 0x0104, 0x357c, 0x4800, 0x0044, 0x41f9, 0x4800, 0x0000, 0x43f9, 0x4fff, 0x0000, 0x10c2, 0x10c3,
        0x10c4, 0x10c5, 0x10c6, 0x20d1, 0x41f9, 0x4800, 0x0000, 0x2168, 0x0001, 0x0101, 0x237c, 0x0010, 0x0000,
        0x0024, 0x237c, 0x0000, 0x1400, 0x002c, 0x237c, 0x02d0, 0x0500, 0x0030, 0x237c, 0x1122, 0x3300, 0x0034,
        0x237c, 0x0000, 0x0001, 0x0038, 0x45f9, 0x4ffe, 0x0000, 0x2412, 0x7002, 0x2540, 0x0008, 0x7007, 0x2540,
        0x0004, 0x4e71, 0x262a, 0x000c, 0x3839, 0x00df, 0xf01e, 0x203c, 0x4001, 0x8001, 0x323c, 0x0257, 0x2540,
        0x0010, 0x0680, 0x0001, 0x0001, 0x51c9, 0xfff4, 0x2a2a, 0x000c, 0x7001, 0x2540, 0x0004, 0x237c, 0x0000,
        0x0000, 0x0020, 0x237c, 0x0010, 0xc850, 0x0024, 0x237c, 0x0001, 0x0042, 0x0030, 0x237c, 0x0000, 0x0002,
        0x0038, 0x237c, 0x0010, 0x0000, 0x0008, 0x237c, 0x0000, 0x1400, 0x000c, 0x237c, 0x0000, 0x0001, 0x0004,
        0x2029, 0x0010, 0x0800, 0x0000, 0x66f6, 0x48e8, 0x003c, 0x0204, 0x217c, 0x600d, 0x600d, 0x0200, 0x60fe};
    std::vector<uint8_t> rom(1 << 20, 0xff);
    size_t at = 0;
    for (uint16_t v : program) { rom[at++] = v >> 8; rom[at++] = v; }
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
    bool ntsc = false, plus = false, a600 = false, a1200 = false, card = false, a4000 = false, fast = false, next = false, cd32 = false;
    int seed = 1;
    for (int i = 1; i < argc; i++) {
        const std::string a = argv[i];
        if (a == "--ntsc") ntsc = true;
        else if (a == "--plus") plus = true;
        else if (a == "--a600") plus = a600 = true;
        else if (a == "--a1200") plus = a600 = a1200 = true;
        else if (a == "--card") plus = a600 = a1200 = card = true;
        else if (a == "--a4000") plus = a600 = a1200 = card = a4000 = true;
        else if (a == "--fast") plus = a600 = a1200 = card = a4000 = fast = true;
        else if (a == "--next") plus = a600 = a1200 = card = a4000 = fast = next = true;
        else if (a == "--cd32") plus = a600 = a1200 = cd32 = true;
        else if (a == "--rom" && i + 1 < argc) rom_path = argv[++i];
        else if (a == "--font" && i + 1 < argc) font = argv[++i];
        else if (a == "--seed" && i + 1 < argc) seed = atoi(argv[++i]);
        else fail("unknown option " + a);
    }
    setvbuf(stdout, nullptr, _IOLBF, 0);
    Verilated::randReset(2);
    Verilated::randSeed(seed);
    Board b(a1200, fast, seed);
    Screen screen(b, font);

    // What another core left in the SDRAM.
    require(b.used() > 0x500000, "the SDRAM should start with noise in it");

    // Who is there?
    b.grant();
    require(b.ask(IDENTITY, 0) == 0x4546 && b.ask(IDENTITY, 1) == 0x3153, "the mailbox isn't a FES computer");
    for (int i = 0; i < 8; i++)                          // bytes 00, 11, 22 and so on, the first one low
        require(b.ask(IDENTITY, 8 + i) == 0x1100 + 0x2222 * i, "the build's identity is wrong");
    const int capabilities = b.ask(IDENTITY, 7);
    printf("Capabilities %04x\n", capabilities);
    // Video, keyboard, pads and sound; mouse; memory window and session display. The disks, the CD and the settings are in the next word.
    require(capabilities == 0x310f && b.ask(IDENTITY, 16) == (cd32 ? 0x602 : 0x443), "the capabilities are wrong");
    require(b.ask(ROM_INFO, 0) == 0 && b.ask(ROM_INFO, 1) == (cd32 || next ? 16 : plus ? 8 : 4) && b.ask(ROM_INFO, 2) == 0, "it should want another size of ROM");
    b.check_standard();                                  // PAL, after the retune that begins every session
    require(b.ask(DATA_INFO, 0) == 4 && b.ask(DATA_INFO, 1) == 5 && b.ask(DATA_INFO, 2) == 1 && b.ask(DATA_INFO, 3) == 0, "the settings are not a machine's model");
    b.refuses(BAD_STATE, EXECUTION, 0, 1, "to start without a ROM");
    b.refuses(BAD_STATE, MENU_CONTROL, 1, 1, "the screen to the CPU while the display is quiet");
    b.refuses(BAD_ARGUMENT, MENU_CONTROL, 1, 9, "an unknown screen mode");

    // The ROM, in byte pairs with the first in the low half. The 68000 is big-endian.
    auto rom = load_hex(rom_path);
    if (plus) rom.insert(rom.end(), rom.begin(), rom.begin() + 256 * 1024);     // twice in 512 KB
    if (cd32 || next) for (int i = 0; i < 512 * 1024; i++) rom.push_back(b.random());  // the extended ROM
    auto header = [&](int opcode, uint32_t size, uint32_t crc) {
        b.ask(opcode, 0, size & 0xffff); b.ask(opcode, 1, size >> 16);
        b.ask(opcode, 2, crc & 0xffff); b.ask(opcode, 3, crc >> 16);
    };
    b.all_clocks = false;
    uint64_t from = b.clocks;
    auto upload = [&](const std::vector<uint8_t> &image) {
        header(ROM_BEGIN, image.size(), crc32(image.data(), image.size()));
        for (size_t i = 0; i < image.size(); i += 2) b.ask(ROM_DATA, i / 2 & 0xff, image[i] | image[i + 1] << 8);
        b.ask(ROM_COMMIT);
    };
    upload(rom);
    require(b.ask(ROM_INFO, 2) == 2, "the ROM is not accepted");
    for (size_t i = 0; i < rom.size(); i += 2)
        require(b.peek(ROM + i) == (rom[i] << 8 | rom[i + 1]), "the ROM differs in SDRAM at " + std::to_string(i));
    printf("ROM: %zu KB in %.0f ms\n", rom.size() / 1024, (b.clocks - from) * 35.2e-6);

    // A hard disk of 4 MB and a floppy, with noise in their sectors.
    auto noise = [&](size_t n) { std::vector<uint8_t> v(n); for (auto &x : v) x = b.random(); return v; };
    const auto hard_disk = b.hard_disk = cd32 ? std::vector<uint8_t>() : noise(4 * MiB);
    auto saved = noise(1024);
    if (cd32) {
        b.refuses(2, DISK_CONTROL, 0, DISK_PREPARE, "a hard disk");
        b.ask(DISK_CONTROL, 3, DISK_PREPARE); b.cd = true; b.ask(DISK_CONTROL, 3, DISK_COMMIT_NOW);
        b.run(20000);
        require(b.ask(DISK_INFO, 29) == 3 && b.tables == 1, "the CD's contents are not read");
        require(b.save(0) == 1024 && !b.save(0x20), "the save memory is not offered");
        memcpy(b.memory(SAVES + 0x10000), saved.data(), 1024);
        const uint32_t restore[4] = {0x4d564153, 2, 0, 0};
        memcpy(b.memory(SAVES + 0x10), restore, 16);
        b.run(60000);
        require(b.save(0x20) == 2, "the save memory does not take the host's image");
    } else {
        b.insert(0, {8192, 0, 128, 2, 32, 0, 0, 0});
        const auto adf = noise(901120);
        const uint32_t crc = crc32(adf.data(), adf.size());
        memcpy(b.memory(FLOPPY), adf.data(), adf.size());
        from = b.clocks;
        b.insert(1, {1760, 0, 80, 2, 11, uint16_t(crc), uint16_t(crc >> 16), 0});
        printf("The floppy's check took %.0f ms\n", (b.clocks - from) * 35.2e-6);
        b.refuses(2, DISK_CONTROL, 3, DISK_PREPARE, "a third drive");
    }
    // The standard, which changes nothing that came before. One that is there already takes no time.
    b.standard(true);
    if (!ntsc) b.standard(false);
    from = b.clocks;
    b.standard(ntsc);
    require(b.clocks - from < 1000, "the same standard again should change nothing");
    b.ask(DATA_CONTROL, 0, DATA_BEGIN);
    for (int i = 0; i < 4; i++) b.ask(DATA_WRITE, i, i ? 0 : 2);
    b.refuses(BAD_ARGUMENT, DATA_CONTROL, 0, DATA_COMMIT, "a third standard");
    for (size_t i = 0; i < rom.size(); i += 2)
        require(b.peek(ROM + i) == (rom[i] << 8 | rom[i + 1]), "the ROM differs after a change of standard at " + std::to_string(i));
    require(b.t.exec_reset && b.pictures == 0, "the machine should be held until its release");

    // Run, with all clocks at first once the RAM is cleared.
    from = b.clocks;
    b.ask(EXECUTION, 0, 1);
    while (b.t.exec_reset) { require(b.clocks - from < 60000000, "the machine never starts"); b.run(1); }
    b.run(8);                                            // the last zeros are still on their way
    require(b.used() == 0, "the machine starts with something in its RAM");
    printf("The machine waited %.0f ms for its RAM\n", (b.clocks - from) * 35.2e-6);
    b.all_clocks = true;
    from = b.clocks;
    b.ask(MENU_CONFIGURE, 0, 1); b.ask(MENU_CONTROL, 0, 1);
    b.run(32);
    for (int mode : {1, 3, 5, 7, 0}) require(b.ask(MENU_CONTROL, 1, mode) == 0, "the CPU can't have the screen");
    b.run(3 * b.frame());
    require(!b.t.exec_reset && b.pictures >= 2, "no picture after three frames");
    b.all_clocks = false;
    auto report = [&](int offset) { return b.peek(RAM + 0x400 + offset); };
    auto done = [&] { return report(0) == 0x444f && report(2) == 0x4e45; };
    while (!done() && report(0) != 0x5452 && b.clocks - from < 400ull * b.frame()) b.run(b.frame() / 4);
    screen.print();
    require(done(), "the diagnostic doesn't come to its end");
    printf("The tests took %.2f s of the machine's time\n", (b.clocks - from) * 35.2e-9);
    require(report(4) == 19 && report(6) == 0, "tests failed");
    for (int i = 0; i < 19; i++) {
        const int result = b.peek(RAM + 0x408 + i) >> (i & 1 ? 0 : 8) & 0xff;
        const bool absent = (i == 2 && plus && !a4000) || (i == 16 && a600 && !a1200) || (i == 18 && !plus) ||
                            (cd32 && i >= 15 && i <= 17);                          // slow RAM, fast RAM, ECS, disks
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

    // The diagnostic wrote a sector of the hard disk with what was there.
    if (!cd32) {
        require(b.sectors_read == 2 && b.sectors_written == 1 && b.hard_disk == hard_disk, "the hard disk's image is wrong");
        b.ask(DISK_CONTROL, 0, DISK_FREEZE);
        require(b.ask(DISK_INFO, 6) == 3 && b.ask(DISK_INFO, 7) == 1, "the hard disk should be frozen, dirty and quiet");
        b.ask(DISK_CONTROL, 0, DISK_SAVED); b.ask(DISK_CONTROL, 0, DISK_RESUME);
    }

    // Ctrl and both Amiga keys restart the program and keep the memory.
    b.ask(KEYBOARD, 8, 1 << 0 | 1 << 3 | 1 << 7);
    b.run(2 * b.frame());
    require(screen.line(13).substr(1, 5) == "Mouse" && b.used() > 1000, "a reset from the keyboard should keep the memory");
    b.ask(KEYBOARD, 8, 0);
    for (int i = 0; done(); i++) { require(i < 100, "a reset from the keyboard does nothing"); b.run(b.frame() / 4); }

    // A hold, for which the display has to be quiet, stops the machine and keeps the
    // ROM; a release starts it again.
    b.all_clocks = true;
    b.refuses(BAD_STATE, EXECUTION, 0, 0, "a hold while the display is on");
    b.refuses(BAD_STATE, DATA_CONTROL, 0, DATA_BEGIN, "another standard while the machine runs");
    b.ask(DATA_CONTROL, 0, DATA_FREEZE);
    require(b.ask(DATA_READ, 0) == ntsc, "the setting reads wrong");
    b.ask(DATA_CONTROL, 0, DATA_RESUME);
    b.ask(MENU_CONTROL, 0, 0);
    b.all_clocks = false;
    const int before = b.pictures;
    b.ask(EXECUTION, 0, 0);
    b.run(3 * b.frame());
    require(b.t.exec_reset && b.pictures <= before + 1, "a hold should stop the pictures");
    require(b.ask(ROM_INFO, 2) == 2, "a hold should keep the ROM");
    b.restart();
    b.ask(EXECUTION, 0, 1);
    b.run(12 * b.frame());
    require(b.pictures >= before + 10 && !done(), "the machine should start again");

    // The same machine in the other standard. The change comes right after the hold, with a picture on its way.
    b.ask(EXECUTION, 0, 0);
    b.standard(!ntsc);
    b.restart();
    const int shown = b.pictures, sounded = b.sounds;
    b.ask(EXECUTION, 0, 1);
    b.run(8 * b.frame());
    require(b.pictures >= shown + 6 && b.sounds > sounded + 40, "the machine should start in the other standard");

    // The program saves, and a hold leaves the window drained.
    if (cd32) {
        require(!b.save(0x30), "the diagnostic saves nothing");
        b.ask(EXECUTION, 0, 0);
        const auto page = noise(16);
        std::copy(page.begin(), page.end(), saved.begin() + 0x2b * 16);
        upload(save_rom(0x2b, page.data()));
        b.restart();
        b.ask(EXECUTION, 0, 1);
        for (int i = 0; i < 8 && !b.save(0x30); i++) b.run(b.frame() / 4);
        require(b.save(0x30) == 1, "the save memory's image does not come");
        require(!memcmp(b.memory(SAVES + 0x30000), saved.data(), 1024), "the save memory's image is wrong");
        b.ask(EXECUTION, 0, 0);
        b.drain();
        printf("The save memory came from the host and went back with a page changed\n");
    }

    if (next) {
        b.ask(EXECUTION, 0, 0);
        upload(graphics_rom());
        std::fill_n(b.memory(GRAPHICS), 0x10000, 0);
        b.restart();
        b.ask(EXECUTION, 0, 1);
        const uint8_t *g = b.memory(GRAPHICS), notes[9] = {0x2f, 0x8f, 0x3f, 0xaf, 0xdf, 0xfe, 0x50, 0x00, 0x01};
        b.listen = true;
        b.all_clocks = true;                                              // HDMI's sync brings the pictures
        for (int i = 0; !b.own_pictures || memcmp(g + 0x200, "\x60\x0d\x60\x0d", 4); i++) {
            require(i < 60, "the graphics board shows no picture"); b.run(b.frame() / 4);
        }
        require(!memcmp(g, notes, 9) && !memcmp(g + 0x101, notes + 1, 4), "the graphics board's configuration or memory is wrong");
        auto noted = [&](int at) { return uint32_t(g[at] << 24 | g[at + 1] << 16 | g[at + 2] << 8 | g[at + 3]); };
        require(noted(0x204) == 0xfe500101 && noted(0x208) == 0x40000000 && noted(0x20c) & 0x2000, "the sound part has no interrupt");
        require(noted(0x210) > 500 && noted(0x210) <= 600, "the sound part's queue is wrong");
        for (int i = 0; b.tones.size() < 600; i++) { require(i < 4, "the sound part is silent"); b.run(b.frame() / 4); }
        require(b.tones.size() == 600, "the sound part sends too much");
        for (uint32_t i = 0; i < 600; i++) require(b.tones[i] == 0x40018001 + i * 0x10001, "the sound part's pair " + std::to_string(i) + " is wrong");
        for (int i = 0; i < 1280 * 720 * 4; i += 4) {
            const int x = i - (5120 * 10 + 80);
            const uint8_t *want = x >= 0 && x < 0x42 * 4 ? g + x : reinterpret_cast<const uint8_t *>("\x11\x22\x33");
            require(!memcmp(g + 0x100000 + i, want, 4), "the graphics board's picture is wrong at " + std::to_string(i));
        }
        b.ask(EXECUTION, 0, 0);
        b.drain();
        printf("The graphics board showed %d pictures of its own and played %zu pairs of samples\n", b.own_pictures, b.tones.size());
    }

    require(b.window(W_FAULT) == 0 && b.read(TRANSPORT_FAULT) == 0, "the shell reports a fault");
    require(!b.t.pll_broken, "the PLL is reconfigured against its rules");
    // The first retune comes before the chips are set up; a PAL run has one change more.
    require(b.t.sleeps == (ntsc ? 2 : 3) && !b.t.sleep_faults,
            "the SDRAM sleeps " + std::to_string(b.t.sleeps) + " times, with " + std::to_string(b.t.sleep_faults) + " faults");
    require(b.t.violations == 0, "the SDRAM saw broken timing rules");
    printf("%s board: ok. %d pictures and %d sound blocks arrived as the machine sent them\n", ntsc ? "NTSC" : "PAL",
           b.pictures, b.sounds);
    b.t.final();
    return 0;
}
