// SPDX-License-Identifier: GPL-3.0-or-later
// The CD32's disc between the host's Disk operations, its ATAPI service and the drive.
//
// usage: Vcd_top [--seed N]
//
// The bench is the host: a window of memory that answers after a random time, and beside
// it the rules of FesOS's atapicd service. It looks at the request page now and then,
// answers a new number, and fills the ring as far as the core says that it has read.
// It is the drive too, which reads from random places, stops at random and pauses.
#include "Vcd_top.h"
#include "verilated.h"
#include <cstdint>
#include <cstdio>
#include <cstdlib>
#include <cstring>
#include <random>
#include <vector>

namespace {
constexpr uint32_t PAGE = 0x02000000, RING = 0x02010000, RING_BYTES = 0x3f0000;
constexpr int INFO = 16, CONTROL = 17, COMMIT = 22;
struct Track { int number, control, start; };                // start: a sector, from the first track's

std::mt19937 rng;
int random(int n) { return int(rng() % unsigned(n)); }
int failures = 0;
void check(bool ok, const char* what, long a = 0, long b = 0) {
    if (ok) return;
    if (failures++ < 20) printf("WRONG: %s: %ld, not %ld\n", what, a, b);
}
uint32_t binary_msf(int sector) { sector += 150; return sector / 4500 << 16 | sector / 75 % 60 << 8 | sector % 75; }
uint8_t disc_byte(int disc, long at) { return uint8_t(at * 2654435761u >> 24 ^ at >> 11 ^ disc * 77); }

struct Host {
    std::vector<uint8_t> memory = std::vector<uint8_t>(0x400000 + 0x10000);
    bool present = false, attention = false;
    int disc = 0, sectors = 0;
    std::vector<Track> tracks;
    uint32_t seq = 0, total = 0, produced = 0;
    long at = 0;                                             // the disc's byte for the ring's next one
    std::vector<uint8_t> answer;
    bool active = false;
    int requests = 0, bad_flags = 0;

    uint64_t get(uint32_t offset) { uint64_t v; memcpy(&v, &memory[offset], 8); return v; }
    void put(uint32_t offset, uint64_t v) { memcpy(&memory[offset], &v, 8); }
    void insert(int d, int n, std::vector<Track> t) { present = attention = true; disc = d; sectors = n; tracks = std::move(t); }

    void respond(int direction) {
        put(0x288, total); put(0x280, uint64_t(direction) << 32 | seq);
        active = direction == 1;
    }
    void command() {
        const uint8_t* c = &memory[0x208];
        ++requests; produced = 0; answer.clear();
        put(0x2c0, uint64_t(seq) << 32);
        total = 0;
        if (!present || attention) { attention = false; return respond(0); }
        if (c[0] == 0x43) {
            check(c[1] == 2, "the table is asked for in minutes", c[1], 2);
            answer = {0, 0, uint8_t(tracks.front().number), uint8_t(tracks.back().number)};
            auto entry = [&](int number, int control, int start) {
                uint32_t m = binary_msf(start);
                for (int b : {0, 0x10 | control, number, 0, 0, int(m >> 16), int(m >> 8 & 255), int(m & 255)}) answer.push_back(uint8_t(b));
            };
            for (auto& t : tracks) entry(t.number, t.control, t.start);
            entry(0xAA, tracks.back().control, sectors);
            answer[1] = uint8_t(answer.size() - 2);
            total = std::min<uint32_t>(uint32_t(answer.size()), c[7] << 8 | c[8]);
            check(total == answer.size(), "room for the table", total, long(answer.size()));
            return respond(1);
        }
        check(c[0] == 0xB9 && c[9] == 0xF8 && c[1] == 0 && c[2] == 0, "a read of whole sectors", c[0], 0xB9);
        int from = (c[3] * 60 + c[4]) * 75 + c[5] - 150, to = (c[6] * 60 + c[7]) * 75 + c[8] - 150;
        check(to == sectors, "a read goes to the lead-out", to, sectors);
        if (from < 0 || from >= to) return respond(0);
        at = from * 2352L; total = uint32_t(to - from) * 2352;
        respond(1);
    }
    void poll() {
        uint64_t w = get(0x200);
        if (uint32_t(w) != seq) {
            seq = uint32_t(w);
            check((w >> 32) == 0x800, "the request's length and flags", long(w >> 32), 0x800);
            return command();
        }
        if (!active) return;
        uint64_t consumed = get(0x240);
        uint32_t read = consumed >> 32 == seq ? uint32_t(consumed) : 0;
        check(read <= produced, "read no more than there is", read, produced);
        uint32_t n = std::min({uint32_t(1 + random(65536)) & ~3u, total - produced, RING_BYTES - (produced - read)});
        for (uint32_t i = 0; i < n; ++i, ++produced)
            memory[0x10000 + produced % RING_BYTES] = answer.empty() ? disc_byte(disc, at + produced) : answer[produced];
        put(0x2c0, uint64_t(seq) << 32 | produced);
        if (produced == total) active = false;
    }
};

struct Bench {
    Vcd_top top; Host host; long clocks = 0;
    int wait = -1, next_poll = 100;
    bool slow = false;                                       // the host looks seldom
    void clock() {
        top.clk = 0; top.eval();
        // The window: an answer after a while, one access at a time.
        bool done = false;
        if (top.req && !top.done) {
            if (wait < 0) wait = random(12);
            else if (wait-- == 0) {
                uint32_t a = uint32_t(top.addr) << 4;
                check(a >= PAGE && a + 16 <= RING + RING_BYTES, "an address of the CD's", a, PAGE);
                uint8_t* p = &host.memory[a - PAGE];
                if (top.we) { for (int i = 0; i < 16; ++i) if (top.be >> i & 1) p[i] = uint8_t(top.wdata[i / 4] >> 8 * (i % 4)); }
                else for (int i = 0; i < 4; ++i) memcpy(&read[i], p + 4 * i, 4);
                done = true; wait = -1;
            }
        }
        if (--next_poll == 0) { host.poll(); next_poll = 1 + random(slow ? 30000 : 3000); }
        top.clk = 1; top.eval();
        top.done = done; for (int i = 0; i < 4; ++i) top.rdata[i] = read[i];
        top.eval(); ++clocks;
    }
    uint32_t read[4] = {};
    int op(int opcode, int index, int argument, bool& error) {
        top.request = 1; top.opcode = opcode; top.index = index; top.argument = argument;
        for (int i = 0; i < 100000; ++i) {
            clock();
            if (top.response_valid) {
                int v = top.response_data; error = top.response_error;
                for (int k = 0; k < 5; ++k) { clock(); check(!top.response_valid, "one answer"); }
                top.request = 0; clock(); clock(); return v;
            }
        }
        check(false, "an operation is answered", opcode); top.request = 0; clock(); error = true; return -1;
    }
    void expect(int opcode, int index, int argument, int value, bool wrong = false) {
        bool error; int v = op(opcode, index, argument, error);
        check(error == wrong && v == value, "a Disk operation's answer", v, value);
    }
    void insert(int d, int n, std::vector<Track> t) {
        expect(CONTROL, 3, 0, 0);
        int before = host.requests;
        for (int i = 0; i < 5000; ++i) clock();
        check(!top.disc && host.requests <= before + 1, "nothing is asked of a drive that is being loaded");
        host.insert(d, n, t);
        expect(CONTROL, 3, 1, 0);
        for (int i = 0; i < 3000000 && !top.disc; ++i) clock();
        check(top.disc, "the disc is there");
        check(top.first_track == t.front().number && top.last_track == t.back().number, "the tracks' numbers", top.last_track, t.back().number);
        auto entry = [&](int track, int control, int start) {
            top.toc_track = track; clock(); clock();
            uint32_t m = binary_msf(start), want = control << 20 | (m >> 16) << 13 | (m >> 8 & 63) << 7 | (m & 127);
            check(top.toc_data == want, "a track in the table", top.toc_data, want);
        };
        for (auto& k : t) entry(k.number, k.control, k.start);
        entry(0, t.back().control, n);
    }
    // Reads count longs from a sector. rate: one in so many clocks takes a long.
    void start(int sector) {
        uint32_t m = binary_msf(sector);
        top.read_start = 1; top.read_from = (m >> 16) << 13 | (m >> 8 & 63) << 7 | (m & 127); clock(); top.read_start = 0;
    }
    void sectors(int sector, long count, int rate) {
        long at = sector * 2352L, limit = clocks + 2000000 + count * (rate + 40L);
        for (long i = 0; i < count && clocks < limit;) {
            top.word_take = random(rate) == 0; top.eval();
            if (top.word_valid && top.word_take) {
                uint32_t want = 0;
                for (int k = 0; k < 4; ++k) want = want << 8 | disc_byte(host.disc, at + 4 * i + k);
                check(top.word == want, "a long of the disc", top.word, want); ++i;
                if (failures > 20) return;
            }
            check(!top.read_error, "no error");
            clock();
            if (i == count) { top.word_take = 0; return; }
        }
        top.word_take = 0;
        check(count == 0, "the sectors come", sector);
    }
};
}

int main(int argc, char** argv) {
    int seed = argc == 3 && !strcmp(argv[1], "--seed") ? atoi(argv[2]) : 1;
    rng.seed(unsigned(seed));
    auto bench = new Bench; auto& b = *bench; auto& t = b.top;
    t.rst = 1; for (int i = 0; i < 5; ++i) b.clock();
    t.rst = 0; for (int i = 0; i < 1000; ++i) b.clock();
    check(b.host.requests == 0 && !t.disc, "nothing is asked of an empty drive", b.host.requests);

    // The unit: DiskInfo, and what it refuses.
    int info[8] = {2048, 0, 0, 943718400 >> 16, 0, 1, 0, 0};
    for (int i = 0; i < 8; ++i) b.expect(INFO, 24 + i, 0, info[i]);
    b.expect(INFO, 24, 1, 3, true); b.expect(INFO, 0, 0, 2, true); b.expect(CONTROL, 0, 0, 2, true);
    b.expect(CONTROL, 3, 6, 3, true); b.expect(CONTROL, 3, 1, 4, true);
    for (int i = 3; i < 6; ++i) b.expect(CONTROL, 3, i, 4, true);
    b.expect(COMMIT, 24, 0, 4, true);

    // A disc of data and music, then others.
    b.insert(1, 9000, {{1, 4, 0}, {2, 0, 4000}, {3, 0, 7001}});
    b.expect(INFO, 29, 0, 3); b.expect(INFO, 31, 0, 1);
    b.start(16); b.sectors(16, 588 * 20 + 7, 3);
    for (int i = 0; i < 12; ++i) {                           // one read breaks off another, wherever it is
        int s = random(8900); b.slow = i & 1;
        b.start(s); for (int k = random(30000); k > 0; --k) b.clock();
        if (random(2)) { s = random(8900); b.start(s); }
        b.sectors(s, random(20000), 1 + random(8));
        if (random(3) == 0) {
            t.read_stop = 1; b.clock(); t.read_stop = 0;
            for (int k = 0; k < 20000; ++k) { b.clock(); check(!t.word_valid, "nothing after a stop"); if (failures) break; }
        }
    }
    b.slow = false;
    b.start(100); b.sectors(100, 588L * 2000, 1);            // past the end of the ring
    b.start(8990); b.sectors(8990, 588 * 10, 2);             // to the end of the disc
    for (int k = 0; k < 20000; ++k) { b.clock(); check(!t.word_valid && !t.read_error, "the disc has ended"); if (failures) break; }

    // A read that the host refuses.
    b.start(9500);
    bool refused = false;
    for (int k = 0; k < 100000; ++k) { b.clock(); refused |= t.read_error; }
    check(refused, "a refused read is an error");
    b.start(5); b.sectors(5, 1000, 2);

    // Out in the middle of a read, and in again.
    b.start(50); b.sectors(50, 3000, 2);
    b.expect(CONTROL, 3, 2, 0); check(!t.disc, "the disc is out"); b.host.present = false;
    b.expect(INFO, 29, 0, 1); b.expect(INFO, 31, 0, 2);
    std::vector<Track> many; for (int i = 1; i <= 99; ++i) many.push_back({i, i == 1 ? 4 : 0, (i - 1) * 300});
    b.insert(2, 30000, many);
    b.start(29000); b.sectors(29000, 5000, 2);
    b.insert(3, 400, {{1, 4, 0}});                           // straight over the last one
    b.start(0); b.sectors(0, 5000, 2);

    if (failures) { printf("%d WRONG\n", failures); return 1; }
    printf("the CD's link, seed %d: %ld clocks, %d requests\n", seed, b.clocks, b.host.requests);
}
