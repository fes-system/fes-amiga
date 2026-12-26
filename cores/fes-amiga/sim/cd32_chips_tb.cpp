// SPDX-License-Identifier: GPL-3.0-or-later
// Akiko, the drive, the save memory and the pad, used the way the CD32's ROM uses them
// (docs/cd32.md), against models of what memory, the disc and the lines should hold.
//
//   Vcd32_chips_top [--seed N]
#include "Vcd32_chips_top.h"
#include "verilated.h"
#include <cstdint>
#include <cstdio>
#include <cstdlib>
#include <cstring>
#include <random>
#include <vector>

namespace {
std::mt19937 rng;
unsigned any(unsigned n) { return rng() % n; }
int failures = 0, checks = 0;
bool check(bool ok, const char* what, long got = 0, long want = 0) {
    ++checks;
    if (!ok && failures++ < 25) printf("WRONG: %s: %lx, not %lx\n", what, got, want);
    return ok;
}
enum { ID = 0x00, INTREQ = 0x04, INTENA = 0x08, SECTORS = 0x10, BUFFERS = 0x14, INDEX = 0x18, ENDS = 0x1c, SLOTS = 0x20,
       SWITCHES = 0x24, BYTE = 0x28, I2C = 0x30, C2P = 0x38 };
enum : uint32_t { SUBCODE = 1u << 31, TAKES = 1 << 30, HAS = 1 << 29, RECEIVED = 1 << 28, SENT = 1 << 27, SECTOR = 1 << 26 };
constexpr uint32_t SECTOR_BASE = 0x30000, BUFFER_BASE = 0x4c400;
int bcd(int v) { return v / 10 << 4 | v % 10; }
struct Msf { int m, s, f; explicit Msf(int n) : m(n / 4500), s(n / 75 % 60), f(n % 75) {} };    // from the lead-in
struct Track { int number, control, start; };

struct Bench {
    Vcd32_chips_top t;
    std::vector<uint8_t> ram = std::vector<uint8_t>(2 << 20);
    long clocks = 0;
    int dma_wait = 0;
    // The disc: sectors from 150 on, whose bytes the time and place give.
    std::vector<Track> tracks; int lead_out = 0;
    bool reading = false, starve = false; int from = 0; long longs = 0;
    std::vector<std::pair<int16_t, int16_t>> sound; bool listen = false;

    static uint8_t byte(int sector, int at) {
        Msf m(sector);
        if (at < 12) return at == 0 || at == 11 ? 0 : 0xff;
        if (at < 16) return uint8_t(at == 12 ? bcd(m.m) : at == 13 ? bcd(m.s) : at == 14 ? bcd(m.f) : 1);
        return uint8_t((sector * 2352u + at) * 2654435761u >> 23);
    }
    static uint32_t word(int sector, int n) { uint32_t v = 0; for (int i = 0; i < 4; ++i) v = v << 8 | byte(sector, 4 * n + i); return v; }
    void disc_lines() {
        const int s = from + int(longs / 588);
        t.word_valid = reading && s < lead_out && !starve;
        t.word = word(s, int(longs % 588));
    }
    void clock() {
        disc_lines(); t.eval();
        const bool take = t.word_valid && t.word_take, start = t.read_start, stop = t.read_stop;
        const uint32_t at = t.read_from; const int asked = t.toc_track;
        const bool req = t.dma_req && !t.dma_ack;
        bool ack = false; uint32_t data = rng();
        if (req && dma_wait-- <= 0) {
            ack = true; dma_wait = int(any(6));
            uint8_t* p = &ram[t.dma_addr << 2];
            if (t.dma_we) { for (int i = 0; i < 4; ++i) if (t.dma_be >> (3 - i) & 1) p[i] = uint8_t(t.dma_wdata >> (24 - 8 * i)); }
            else data = uint32_t(p[0]) << 24 | p[1] << 16 | p[2] << 8 | p[3];
        }
        t.clk = 1; t.eval();
        t.dma_ack = ack; t.dma_rdata = data;
        if (take) ++longs;
        if (stop) reading = false;
        if (start) { reading = true; longs = 0; from = int((at >> 13) * 4500 + (at >> 7 & 63) * 75 + (at & 127)); }
        t.toc_data = 0;
        auto entry = [&](int control, int n) { Msf m(n); t.toc_data = uint32_t(control << 20 | m.m << 13 | m.s << 7 | m.f); };
        if (asked == 0 && !tracks.empty()) entry(tracks.back().control, lead_out);
        for (auto& k : tracks) if (k.number == asked) entry(k.control, k.start);
        t.clk = 0; disc_lines(); t.eval();
        if (listen && (sound.empty() || sound.back() != std::make_pair(int16_t(t.audio_l), int16_t(t.audio_r))))
            sound.push_back({int16_t(t.audio_l), int16_t(t.audio_r)});
        if (++clocks > 40'000'000) { puts("WRONG: it never ends"); exit(1); }
    }
    void run(int n) { while (n--) clock(); }

    // The processor.
    uint32_t cycle(bool read, int at, uint32_t v, int be) {
        t.sel = 1; t.rw = read; t.addr = at >> 2; t.wdata = v; t.be = be;
        run(4 + int(any(3)));
        v = t.rdata; t.sel = 0; t.rw = 1; run(2 + int(any(3)));
        return v;
    }
    uint32_t get(int at) { return cycle(true, at, 0, 15); }
    void put(int at, uint32_t v) { cycle(false, at, v, 15); }
    void put8(int at, int v) { cycle(false, at & ~3, v * 0x01010101u, 8 >> (at & 3)); }
    void put16(int at, int v) { cycle(false, at & ~3, v * 0x10001u, at & 2 ? 3 : 12); }

    // Commands to the drive, as cd.device sends them, and its answers out of the ring.
    int sent = 0, received = 0, sequence = 0;
    void send(std::vector<uint8_t> c, bool good = true) {
        sequence = sequence % 15 + 1; c[0] |= uint8_t(sequence << 4);
        int sum = 0; for (int b : c) sum += b;
        c.push_back(uint8_t(~sum - !good));
        for (int b : c) { ram[BUFFER_BASE + 0x200 + sent] = uint8_t(b); sent = (sent + 1) & 255; }
        put8(0x1d, sent);
    }
    std::vector<uint8_t> answer(int length, int limit = 400000) {
        std::vector<uint8_t> a;
        put8(0x1f, received + length);
        const long end = clocks + limit;
        while (!(get(INTREQ) & RECEIVED) && clocks < end) run(20);
        if (!check(get(INTREQ) & RECEIVED, "an answer comes", length)) { a.resize(size_t(length)); return a; }
        int sum = 0;
        for (int i = 0; i < length; ++i) { a.push_back(ram[BUFFER_BASE + received]); sum += a.back(); received = (received + 1) & 255; }
        check((sum & 255) == 255, "an answer's sum", sum & 255, 255);
        check((get(INDEX) >> 8 & 255) == uint32_t(received), "the receive index", get(INDEX) >> 8 & 255, received);
        return a;
    }
    void silence(int n) {
        run(n); check((get(INDEX) >> 8 & 255) == uint32_t(received), "no answer", get(INDEX) >> 8 & 255, received);
    }
    void short_answer(int status, const char* what) {
        auto a = answer(3); check(a[1] == status, what, a[1], status);
        check(a[0] >> 4 == sequence, "an answer's sequence", a[0] >> 4, sequence);
    }
    void play(int first, int last, int kind, int speed) {
        Msf a(first), b(last);
        send({4, uint8_t(bcd(a.m)), uint8_t(bcd(a.s)), uint8_t(bcd(a.f)), uint8_t(bcd(b.m)), uint8_t(bcd(b.s)), uint8_t(bcd(b.f)),
              uint8_t(kind), uint8_t(speed), 0, 4, 0});
    }

    // The save memory's bus, with the ROM's way to begin: both lines fall at once.
    void lines(int scl, int sda) { put(I2C, uint32_t(scl) << 31 | uint32_t(sda) << 30 | 0xc000); run(3); }
    void begin() { lines(1, 1); lines(0, 0); }
    void end() { lines(0, 0); lines(1, 0); lines(1, 1); }
    bool out(int v) {
        for (int i = 7; i >= 0; --i) { int b = v >> i & 1; lines(0, b); lines(1, b); lines(0, b); }
        put(I2C, 0x8000); put(I2C, 0x80008000); run(3);
        const bool ack = !(get(I2C) >> 30 & 1);
        put(I2C, 0x8000); return ack;
    }
    int in(bool more) {
        int v = 0;
        for (int i = 0; i < 8; ++i) { put(I2C, 0x8000); put(I2C, 0x80008000); run(3); v = v << 1 | int(get(I2C) >> 30 & 1); put(I2C, 0x8000); }
        lines(0, !more); lines(1, !more); lines(0, !more);
        return v;
    }
};

void planes(Bench& b) {
    for (int round = 0; round < 40; ++round) {
        uint32_t chunky[8]; for (auto& c : chunky) { c = rng(); b.put(C2P, c); }
        for (int p = 0; p < 8; ++p) {
            uint32_t want = 0;
            for (int i = 0; i < 32; ++i) want = want << 1 | (chunky[i / 4] >> (24 - i % 4 * 8 + p) & 1);
            uint32_t got = b.get(C2P); check(got == want, "a plane", got, want);
        }
    }
    const uint32_t test[8] = {0xffffffff, 0, 0xffffffff, 0, 0, 0, 0, 0};
    for (auto v : test) { b.put16(C2P, v >> 16); b.put16(C2P + 2, v & 0xffff); }         // in halves
    for (int p = 0; p < 8; ++p) { uint32_t got = b.get(C2P); check(got == 0xf0f00000, "a plane", got, 0xf0f00000); }
}

void saves(Bench& b) {
    std::vector<int> model(1024, -1);
    for (int round = 0; round < 40; ++round) {
        const int at = int(any(1024)), n = 1 + int(any(16)), chip = 0xa0 | at >> 8 << 1;
        b.begin(); check(b.out(chip), "the memory answers"); check(b.out(at & 255), "an address is taken");
        int p = at;
        for (int i = 0; i < n; ++i) { int v = int(any(256)); check(b.out(v), "a byte is taken"); model[p] = v; p = (p & ~15) | ((p + 1) & 15); }
        b.end();
        const int from = any(2) ? at & ~15 : int(any(1024));
        b.begin(); b.out(0xa0 | from >> 8 << 1); b.out(from & 255);
        b.lines(0, 1); b.begin(); check(b.out(0xa1 | from >> 8 << 1), "a read is taken");
        for (int i = 0; i < 24; ++i) {
            int v = b.in(i < 23), a = (from + i) & 1023;
            if (model[a] >= 0) check(v == model[a], "a saved byte", v, model[a]);
        }
        b.end();
    }
    b.begin(); check(!b.out(0x50), "another device's address is left alone"); b.end();
    b.run(10); check(b.t.idle, "the bus is idle");
    for (int a = 0; a < 1024; ++a) if (model[a] >= 0) {
        b.t.host_addr = a; b.run(3); check(b.t.host_rdata == model[a], "the host's view", b.t.host_rdata, model[a]);
    }
    b.t.host_addr = 0x123; b.t.host_wdata = 0x5a; b.t.host_we = 1; b.clock(); b.t.host_we = 0;
    b.begin(); b.out(0xa2); b.out(0x23); b.lines(0, 1); b.begin(); b.out(0xa3);
    int v = b.in(false); check(v == 0x5a, "a byte from the host", v, 0x5a); b.end();
}

void potgo(Bench& b, int v) { b.t.potgo = v; b.t.potgo_we = 1; b.run(8); b.t.potgo_we = 0; b.run(3); }
void pad(Bench& b) {
    for (int held = 0; held < 128; held += held < 8 ? 1 : 1 + int(any(9))) {
        b.t.buttons = held; b.t.pin6_out = 0; b.t.pin6 = 0; potgo(b, 0xff00);
        check(b.t.fire_n == !(held & 2) && (b.t.potinp >> 14 & 1) == !(held & 1), "a joystick's two buttons");
        // Some programs set START, which discharges the pins for the next eight lines.
        const int start = held & 1 ? 0 : 0xff;
        b.t.pin6_out = 1; b.t.pin6 = 1; potgo(b, 0xff00 | start); potgo(b, 0x6f00 | (any(4) ? 0 : start));
        int got = 0;
        for (int i = 0; i < 10; ++i) {
            got |= (b.t.potinp >> 14 & 1) << i;
            b.t.pin6 = 0; b.run(3); b.t.pin6 = 1; b.run(3);
        }
        check(got == ((~held & 127) | 128), "a pad's bits", got, (~held & 127) | 128);
        b.run(9 * 227 * 8);                                  // the discharge ends
    }
    potgo(b, 0xff00); b.t.pin6_out = 0;
}

// The table of the disc below.
void table_entry(const std::vector<uint8_t>& e, int k) {
    const int point[6] = {0xa0, 0xa1, 0xa2, 1, 2, 3}, start[6] = {0, 0, 1000, 150, 400, 700}, control[6] = {4, 0, 0, 4, 0, 0};
    Msf m(start[k]); if (k < 2) m.m = k ? 3 : 1;
    check(e[0] == 6 && e[5] == point[k] && e[3] == (control[k] << 4 | 1), "an entry of the table", e[5], point[k]);
    check(e[10] == bcd(m.m) && e[11] == bcd(m.s) && e[12] == bcd(m.f), "a time in the table", e[11] << 8 | e[12], bcd(m.s) << 8 | bcd(m.f));
}

// CD32Load's music player has no DMA: the processor moves every byte, and what comes interrupts it.
void by_hand(Bench& b) {
    const int tx = int(b.get(INDEX) >> 16 & 255), rx = int(b.get(INDEX) >> 8 & 255);
    b.put(INTENA, HAS); b.put(SWITCHES, b.get(SWITCHES) & 0x11800000);
    std::vector<uint8_t> in;
    auto poll = [&] {
        while (b.get(INTREQ) & HAS) { check(!b.t.int2_n, "a byte interrupts"); in.push_back(uint8_t(b.get(BYTE) >> 24)); }
    };
    auto send = [&](std::vector<uint8_t> c) {
        b.sequence = b.sequence % 15 + 1; c[0] |= uint8_t(b.sequence << 4);
        int sum = 0; for (int v : c) sum += v;
        c.push_back(uint8_t(~sum));
        for (int v : c) {
            for (long end = b.clocks + 200000; !(b.get(INTREQ) & TAKES) && b.clocks < end;) poll();
            check(b.get(INTREQ) & TAKES, "a byte is taken"); b.put8(BYTE, v);
            check(!(b.get(INTREQ) & TAKES), "one at a time");
        }
    };
    auto answer = [&](int length) {
        for (long end = b.clocks + 400000; int(in.size()) < length && b.clocks < end;) poll();
        if (!check(int(in.size()) >= length, "an answer comes by hand", long(in.size()), length)) in.resize(size_t(length));
        std::vector<uint8_t> a(in.begin(), in.begin() + length); in.erase(in.begin(), in.begin() + length);
        int sum = 0; for (int v : a) sum += v;
        check((sum & 255) == 255, "its sum", sum & 255, 255);
        return a;
    };
    for (int i = 0; i < 7; ++i) { send({5, 0}); send({5, 1}); }
    send({4, 0, 0, 0, 0, 0, 0, 3, 0, 0, 0, 0});
    auto a = answer(3); check(a[0] == (b.sequence << 4 | 4) && a[1] == 1, "the table is on its way", a[1], 1);
    for (int i = 0; i < 8; ++i) table_entry(answer(16), i % 6);
    // The answer to the next command waits for the entry that is on its way.
    auto expect = [&](int status, const char* what) {
        do {
            for (long end = b.clocks + 400000; in.empty() && b.clocks < end;) poll();
            a = answer(!in.empty() && in[0] == 6 ? 16 : 3);
        } while (a[0] == 6);
        check(a[0] >> 4 == b.sequence && a[1] == status, what, a[0] << 8 | a[1], b.sequence << 12 | status);
    };
    Msf from(400), to(402);
    send({4, uint8_t(bcd(from.m)), uint8_t(bcd(from.s)), uint8_t(bcd(from.f)), uint8_t(bcd(to.m)), uint8_t(bcd(to.s)), uint8_t(bcd(to.f)), 0, 0, 0, 4, 0});
    expect(9, "music"); send({3}); expect(9, "off the pause");
    a = answer(3); check(a[0] == 4 && a[1] == 1, "the music is over", a[0] << 8 | a[1], 0x401);
    send({2}); expect(1, "a pause"); b.run(20000); poll(); check(in.empty(), "nothing else comes", long(in.size()));
    check((b.get(INDEX) >> 8 & 0xffff) == uint32_t(tx << 8 | rx), "the rings stay where they were", b.get(INDEX) >> 8 & 0xffff, tx << 8 | rx);
    b.put(INTENA, 0); b.put(SWITCHES, 0x79000000);
    b.send({3}); b.short_answer(1, "a command by DMA again");
}

void drive(Bench& b) {
    b.put(SECTORS, SECTOR_BASE); b.put(BUFFERS, BUFFER_BASE);
    b.put(SWITCHES, 0x79000000);
    check(b.get(SECTORS) == SECTOR_BASE && b.get(BUFFERS) == BUFFER_BASE, "the addresses read back");
    check(b.get(INTREQ) & SENT, "nothing is left to send");
    // CD32Load's driver begins with 1D at 0, wherever the index is, and only then writes a
    // command there and where it ends. Nothing else may leave.
    b.send({3}); b.short_answer(0, "a first command");
    b.put8(0x1d, 0); b.run(3000); b.send({3}); b.short_answer(0, "a command after a wrong end"); b.silence(50000);
    b.send({2}); b.short_answer(0, "a pause");
    check((b.get(INDEX) >> 16 & 255) == uint32_t(b.sent), "the transmit index", b.get(INDEX) >> 16 & 255, b.sent);
    // No disc.
    b.send({7}); auto info = b.answer(21); check(info[1] == 0, "information without a disc", info[1], 0);
    b.play(0, 0, 3, 0); b.short_answer(0x80, "no table without a disc");
    b.send({5, 1}); b.silence(20000); check(b.t.led, "the light is on");
    b.send({5, 0x80}); b.short_answer(0, "the light, with an answer"); check(!b.t.led, "the light is off");
    b.send({3}, false); auto wrong = b.answer(3); check(wrong[1] & 0x80, "a wrong sum is an error", wrong[1], 0x80);

    // A disc goes in: news, then the table.
    b.tracks = {{1, 4, 150}, {2, 0, 400}, {3, 0, 700}}; b.lead_out = 1000;
    b.t.first_track = 1; b.t.last_track = 3; b.t.disc = 1;
    auto news = b.answer(3); check(news[0] == 0x0a && news[1] == 1, "a disc is news", news[0], 0x0a);
    b.play(0, 0, 3, 0); b.short_answer(1, "the table is on its way");
    for (int i = 0; i < 12; ++i) table_entry(b.answer(16), i % 6);          // in a pause all the same
    b.send({2}); b.run(300000);                                             // an entry may be on its way
    b.received = int(b.get(INDEX) >> 8 & 255);
    // That entry comes before the answer or right behind it.
    auto pause_at = [&](int back) { return b.ram[BUFFER_BASE + ((b.received - back) & 255)] == (b.sequence << 4 | 2); };
    check(pause_at(3) || (pause_at(3 + 16) && b.ram[BUFFER_BASE + ((b.received - 16) & 255)] == 6), "the pause's answer, and one entry at most");

    // Data, at both speeds, into the slots that are free.
    for (int speed = 0; speed < 2; ++speed) {
        b.put(SWITCHES, 0x79000000); b.put(SWITCHES, 0x7d000000);
        int freed = 0xffff; b.put16(SLOTS, freed);
        const int first = 150 + int(any(200)); int seen = 0;
        b.play(first, 400, 0x80, speed ? 0x40 : 0); b.short_answer(1, "a read"); b.send({3}); b.short_answer(1, "off the pause");
        long began = b.clocks;
        while (seen < 40 && failures < 25) {
            while (!(b.get(INTREQ) & SECTOR) && b.clocks < began + 60000) b.run(10);
            if (!check(b.get(INTREQ) & SECTOR, "a sector comes", seen)) return;
            if (seen == 20) {                                               // no slot is free: the drive waits
                b.run(300000); check((b.get(SLOTS) >> 16) == 0, "every slot is full", b.get(SLOTS) >> 16, 0);
            }
            b.put16(SLOTS, 0);
            uint32_t free = b.get(SLOTS) >> 16;
            while (!(free >> (seen & 15) & 1) && seen < 40) {
                const uint8_t* p = &b.ram[SECTOR_BASE + (seen & 15) * 4096];
                const uint32_t mark = uint32_t(p[0]) << 24 | p[1] << 16 | p[2] << 8 | p[3];
                check(mark == uint32_t(seen & 31), "a slot's count", mark, seen & 31);
                for (int i = 4; i < 2352; ++i) if (!check(p[i] == Bench::byte(first + seen, i), "a sector's byte", p[i], Bench::byte(first + seen, i))) break;
                b.put16(SLOTS, 1 << (seen & 15)); free = b.get(SLOTS) >> 16; ++seen;
                if (seen == 5) {
                    long t = b.clocks; b.run(1); while (!(b.get(INTREQ) & SECTOR)) b.run(5);
                    b.put16(SLOTS, 0); while (!(b.get(INTREQ) & SECTOR)) b.run(5);
                    t = b.clocks - t; const long sector = speed ? 5333 : 10667; // 800000 / 75
                    check(t > sector * 9 / 10 && t < sector * 23 / 10, "a sector's time", t, sector);
                    b.put16(SLOTS, 0); free = b.get(SLOTS) >> 16;
                }
                if (seen > 17 && seen < 22) break;
            }
            began = b.clocks;
        }
        b.send({2}); b.short_answer(1, "a pause"); b.run(20000); b.put16(SLOTS, 0xffff); b.run(30000);
        check(!(b.get(INTREQ) & SECTOR), "no sector in a pause");
    }

    // A read that another command or the lid ends anywhere, often within a sector. The next one is whole.
    for (int cut = 0; cut < 12 && failures < 25; ++cut) {
        b.put(SWITCHES, 0x79000000); b.put(SWITCHES, 0x7d000000); b.put16(SLOTS, 0xffff);
        b.play(150 + int(any(200)), 400, 0x80, 0x40); b.short_answer(1, "a read to cut"); b.send({3}); b.short_answer(1, "off the pause");
        b.run(2000 + int(any(16000)));
        if (cut % 3 == 0) { b.send({2}); b.short_answer(1, "a pause within it"); }
        if (cut % 3 == 1) { b.send({1, 0}); b.short_answer(1, "a stop"); }
        if (cut % 3 == 2) {
            b.t.disc = 0; auto a = b.answer(3); check(a[0] == 0x0a && a[1] == 0, "the disc is out", a[0] << 8 | a[1], 0xa00);
            b.t.disc = 1; a = b.answer(3); check(a[0] == 0x0a && a[1] == 1, "and in", a[0] << 8 | a[1], 0xa01);
            b.send({2}); b.short_answer(1, "a pause");
        }
        const int first = 150 + int(any(200));
        b.play(first, 400, 0x80, 0x40); b.short_answer(1, "the read after it");
        b.put(SWITCHES, 0x79000000); b.put(SWITCHES, 0x7d000000); b.put16(SLOTS, 0xffff);
        b.send({3}); b.short_answer(1, "off the pause");
        for (int seen = 0; seen < 3; ++seen) {
            const long began = b.clocks;
            while (b.get(SLOTS) >> (16 + seen) & 1 && b.clocks < began + 60000) b.run(10);
            if (!check(!(b.get(SLOTS) >> (16 + seen) & 1), "a sector after the cut comes", cut)) break;
            const uint8_t* p = &b.ram[SECTOR_BASE + seen * 4096];
            for (int i = 4; i < 2352; ++i) if (!check(p[i] == Bench::byte(first + seen, i), "a byte after the cut", p[i], Bench::byte(first + seen, i))) break;
        }
        b.send({2}); b.short_answer(1, "a pause");
    }
    b.send({1, 0}); b.short_answer(1, "a stop"); b.put(SWITCHES, 0x79000000);

    // Music: all of it, in order, then the news that it is over.
    b.sound.clear(); b.listen = true;
    b.play(400, 420, 0, 0); b.short_answer(9, "music"); b.send({3}); b.short_answer(9, "off the pause");
    b.put(INTENA, SUBCODE); b.put(SWITCHES, 0xf9000000);
    b.run(12000);
    check(b.get(INTREQ) & SUBCODE && !b.t.int2_n, "a subcode interrupt");
    b.put8(INDEX, 0); check(!(b.get(INTREQ) & SUBCODE) && b.t.int2_n, "and it goes away"); b.put(INTENA, 0); b.put(SWITCHES, 0x79000000);
    b.send({6}); auto q = b.answer(16);
    check(q[4] == 2 && q[5] == 1 && q[3] == 1 && q[10] == 0 && q[11] == 5, "where the music is", q[4] << 8 | q[11], 2 << 8 | 5);
    check(q[7] == 0 && q[8] == q[12] - bcd(400 % 75), "and since when", q[8], q[12] - bcd(400 % 75));
    b.send({2}); b.short_answer(9, "music in a pause"); b.run(30000); b.send({3}); b.short_answer(9, "and out of it");
    auto over = b.answer(3); check(over[0] == 4 && over[1] == 1, "the music is over", over[0] << 8 | over[1], 0x401);
    b.listen = false;
    std::vector<std::pair<int16_t, int16_t>> want;
    for (int n = 0; n < 20 * 588; ++n) {
        const uint32_t w = Bench::word(400 + n / 588, n % 588);
        std::pair<int16_t, int16_t> s{int16_t((w >> 16 & 255) << 8 | w >> 24), int16_t((w & 255) << 8 | (w >> 8 & 255))};
        if (want.empty() || want.back() != s) want.push_back(s);
    }
    size_t k = 0; for (auto& s : b.sound) if (k < want.size() && s == want[k]) ++k;
    check(k == want.size(), "samples of the music in order", long(k), long(want.size()));
    check(b.sound.size() <= want.size() + 6, "and no others", long(b.sound.size()), long(want.size()));
    b.run(1000); check(b.t.audio_l == 0 && b.t.audio_r == 0, "silence after it");

    by_hand(b);

    // The disc goes out in the middle of a play.
    b.play(400, 1000, 0, 0); b.short_answer(9, "music"); b.send({3}); b.short_answer(9, "off the pause"); b.run(20000);
    b.t.disc = 0;
    int ended = 0, changed = 0;
    for (int i = 0; i < 2; ++i) { auto a = b.answer(3); ended += a[0] == 4; changed += a[0] == 0x0a && a[1] == 0; }
    check(ended == 1 && changed == 1, "the news that the disc is out", ended << 4 | changed, 0x11);
    b.silence(50000);
}
}

int main(int argc, char** argv) {
    int seed = argc == 3 && !strcmp(argv[1], "--seed") ? atoi(argv[2]) : 1;
    rng.seed(unsigned(seed)); Verilated::randReset(2); Verilated::randSeed(seed);
    auto bench = new Bench; auto& b = *bench;
    auto& t = b.t;
    t.sel = t.dma_ack = t.disc = t.first_track = t.last_track = t.read_error = t.host_we = t.host_addr = 0;
    t.buttons = t.potgo_we = t.potgo = t.pin6_out = t.pin6 = 0;
    t.rst = 1; t.rw = 1; b.run(5); b.t.rst = 0; b.run(5);
    check(b.get(ID) == 0xc0cacafe, "the identification", b.get(ID), 0xc0cacafe);
    planes(b); saves(b); pad(b); drive(b);
    if (failures) { printf("%d of %d checks are WRONG\n", failures, checks); return 1; }
    printf("the CD32's chips, seed %d: %d checks, %ld clocks\n", seed, checks, b.clocks);
}
