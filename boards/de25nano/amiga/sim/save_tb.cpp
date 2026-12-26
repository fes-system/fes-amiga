// SPDX-License-Identifier: GPL-3.0-or-later
// The CD32's save memory between the machine's I2C lines and the host's memory.
//
// usage: Vsave_top [--seed N]
//
// The bench is the processor, which writes pages at random and at any speed, the CD's
// link, which wants the window all the time, and the host. After every write that the
// host's memory takes, the image that Head names must be one that the save memory held
// after a whole transfer. At a hold it must be the last one.
#include "Vsave_top.h"
#include "verilated.h"
#include <array>
#include <cstdint>
#include <cstdio>
#include <cstdlib>
#include <cstring>
#include <deque>
#include <random>
#include <utility>
#include <vector>

namespace {
constexpr uint32_t BASE = 0x83000000, MAGIC = 0x4d564153, CD = 0x82000000;
constexpr uint32_t OFFER = 0, RESTORE = 0x10, READY = 0x20, HEAD = 0x30, SAVED = 0x10000, EVEN = 0x20000, ODD = 0x30000;
using Image = std::array<uint8_t, 1024>;
std::mt19937 rng;
int random(int n) { return int(rng() % unsigned(n)); }
[[noreturn]] void fail(const char* what, long a = 0, long b = 0) { printf("WRONG: %s: %ld, not %ld\n", what, a, b); exit(1); }
void check(bool ok, const char* what, long a = 0, long b = 0) { if (!ok) fail(what, a, b); }

struct Bench {
    Vsave_top t;
    std::vector<uint8_t> memory = std::vector<uint8_t>(0x40000);
    std::array<uint8_t, 4096> cd{};
    std::deque<std::pair<long, uint32_t>> reads;
    std::deque<long> writes;
    long clocks = 0, cd_accesses = 0;
    bool cd_busy = false;
    int slow = 8;                                            // a long wait of the window: one in so many
    std::vector<Image> held_images;                          // after each whole transfer
    uint32_t head = 0;
    size_t published = 0;                                    // the newest of them that Head has named

    uint32_t word(uint32_t at) { uint32_t v; memcpy(&v, &memory[at], 4); return v; }
    uint32_t control(uint32_t at) {
        if (word(at) != MAGIC) return 0;
        check(!word(at + 8) && !word(at + 12), "a control record ends in zeros");
        return word(at + 4);
    }
    void put(uint32_t at, uint32_t v) { const uint32_t beat[4] = {MAGIC, v, 0, 0}; memcpy(&memory[at], beat, 16); }

    // Head may be looked at whenever the host likes.
    void look() {
        const uint32_t now = control(HEAD);
        if (now == 0) return;
        const uint8_t* image = &memory[now & 1 ? ODD : EVEN];
        if (now != head) { check(now == head + 1, "Head counts", now, head + 1); head = now; }
        for (size_t i = held_images.size(); i-- > published;)
            if (!memcmp(image, held_images[i].data(), 1024)) { published = i; return; }
        fail("the image of Head was never in the save memory", now);
    }
    void clock() {
        t.clk = 0; t.eval();
        if (!cd_busy && random(20) == 0) {
            cd_busy = true; t.cd_req = 1; t.cd_we = random(2); t.cd_addr = (CD - 0x80000000 + 16 * random(256)) >> 4;
            for (int i = 0; i < 4; ++i) t.cd_wdata[i] = rng();
            t.eval();
        }
        const bool taken = !t.rst && !t.win_waitrequest && (t.win_read || t.win_write);
        bool saved = false;
        if (taken) {
            const uint32_t a = t.win_address;
            const bool mine = a >= CD && a < CD + cd.size();
            check(mine || (a >= BASE && a + 16 <= BASE + memory.size()), "an address in the window", a, BASE);
            uint8_t* p = mine ? &cd[a - CD] : &memory[a - BASE];
            if (t.win_write) {
                check(mine || t.win_byteenable == 0xffff, "whole beats", t.win_byteenable, 0xffff);
                check(mine || (a - BASE != RESTORE && (a - BASE < SAVED || a - BASE >= EVEN)), "a write to what the host writes", a);
                memcpy(p, &t.win_writedata, 16); saved = !mine;
                writes.push_back(clocks + 3 + random(random(slow) ? 20 : 400));
            } else reads.push_back({clocks + 3 + random(random(slow) ? 20 : 400), a});
        }
        const bool finished = t.cd_done;
        t.clk = 1; t.eval(); ++clocks;
        if (finished) { t.cd_req = 0; cd_busy = false; ++cd_accesses; }
        t.win_writeresponsevalid = !writes.empty() && writes.front() <= clocks;
        if (t.win_writeresponsevalid) writes.pop_front();
        t.win_readdatavalid = !reads.empty() && reads.front().first <= clocks;
        if (t.win_readdatavalid) {
            const uint32_t a = reads.front().second; reads.pop_front();
            memcpy(&t.win_readdata, a < BASE ? &cd[a - CD] : &memory[a - BASE], 16);
        }
        t.win_waitrequest = random(3) == 0;
        t.eval();
        if (saved && !t.rst) look();
    }
    void run(int n) { while (n--) clock(); }
    bool wait(uint32_t at, uint32_t value, int limit = 200000) {
        while (limit--) { if (control(at) == value) return true; clock(); }
        return false;
    }

    // The processor's side.
    int pace = 4;
    void line(int scl, int sda) { t.scl = scl; t.sda_i = sda && t.sda_o; run(1 + random(pace)); t.sda_i = sda && t.sda_o; }
    void bit(int v) { line(0, v); line(1, v); line(0, v); }
    void byte(int v) {
        for (int i = 7; i >= 0; --i) bit(v >> i & 1);
        line(0, 1); line(1, 1); check(!t.sda_o, "an acknowledge"); line(0, 1);
    }
    // Writes a page of up to 16 bytes. cut: it ends without a stop, after so many bytes.
    void page(Image& model, int at, int count, int cut = -1) {
        line(1, 1); line(1, 0); line(0, 0);
        byte(0xa0 | at >> 8 << 1); byte(at & 255);
        for (int i = 0; i < count; ++i) {
            if (i == cut) return;
            const uint8_t v = uint8_t(rng());
            model[(at & ~15) | ((at + i) & 15)] = v;
            byte(v);
        }
        held_images.push_back(model);                        // the stop is the last edge
        line(0, 0); line(1, 0); line(1, 1);
    }

    // Begins a page that the hold will cut off. Returns whether it has written a byte,
    // which can be on the very clock before the hold.
    bool torn(const Image& model) {
        Image scratch = model;
        const int whole = random(3) ? random(16) : 0;
        page(scratch, random(1024), 16, whole);
        if (random(2)) return whole > 0;
        const int before = pace; pace = 1;
        for (int v = rng(), i = 7; i >= 0; --i) bit(v >> i & 1);
        pace = before;
        return true;
    }

    // Loads the core: the host has an image for it, or none.
    Image start(const Image* image) {
        t.rst = t.held = 1; t.scl = t.sda_i = 1; t.grant_valid = 0; t.cd_req = 0; cd_busy = false;
        run(5); reads.clear(); writes.clear(); t.win_readdatavalid = t.win_writeresponsevalid = 0;
        std::fill(memory.begin(), memory.end(), 0);
        held_images.clear(); head = 0; published = 0;
        t.rst = 0; run(100);
        check(control(OFFER) == 0, "nothing goes out before the grant");
        t.grant_valid = 1;
        check(wait(OFFER, 1024), "the size is offered", control(OFFER), 1024);
        run(random(20000));
        check(control(READY) == 0 && !t.busy, "nothing happens before the host's word");
        if (image) memcpy(&memory[SAVED], image->data(), 1024);
        put(RESTORE, image ? 2 : 1);
        check(wait(READY, image ? 2 : 1), "the host gets its answer", control(READY));
        run(2000);
        check(control(HEAD) == 0 && !t.busy, "a restored image is not a save");
        t.held = 0; run(10);
        return image ? *image : Image{};
    }
    // Holds the machine, waits for the window to drain and returns what the host would keep.
    void hold(Image& kept) {
        t.held = 1; clock(); clock(); clock();
        int limit = 1000000;
        while (t.busy && limit--) clock();
        check(!t.busy, "the window drains");
        const uint32_t n = control(HEAD);
        if (n) memcpy(kept.data(), &memory[n & 1 ? ODD : EVEN], 1024);
    }
};
}

int main(int argc, char** argv) {
    const int seed = argc == 3 && !strcmp(argv[1], "--seed") ? atoi(argv[2]) : 1;
    rng.seed(unsigned(seed));
    Verilated::randReset(2); Verilated::randSeed(seed);
    auto bench = new Bench; auto& b = *bench;
    Image first; for (auto& v : first) v = uint8_t(rng());
    int copies = 0, saves = 0, cuts = 0;

    // Without a write there is no save.
    Image kept = first;
    b.start(nullptr); b.run(5000); b.hold(kept);
    check(b.head == 0 && kept == first, "a save out of nothing", b.head);

    for (int round = 0; round < 60; ++round) {
        b.slow = round % 3 ? 8 : 2; b.pace = round % 2 ? 4 : 60;
        const Image restored = kept;
        Image model = b.start(&kept);
        const int pages = 1 + random(12);
        for (int i = 0; i < pages; ++i) {
            b.page(model, random(1024), 1 + random(16)); ++saves;
            b.run(random(3) ? random(300) : random(60000));  // the next one during the copy, or after it
        }
        // Held at once, later, in the middle of a transfer, or in one that breaks a copy.
        const int how = round % 4;
        if (how == 1) b.run(random(100000));
        if (how == 2) {
            for (int i = 0; i < 1000000 && b.t.busy; ++i) b.clock();
            check(!b.t.busy, "a copy comes to an end");
            b.torn(model); ++cuts;
        }
        if (how == 3) {
            // The image of an earlier transfer stays, or the restored one.
            b.run(random(4000));
            const bool copying = b.t.busy;
            const bool wrote = b.torn(model); ++cuts;
            b.hold(kept);
            check(kept == (b.head ? b.held_images[b.published] : restored), "a whole transfer is kept", round, how);
            check((copying && wrote) || kept == model, "the last whole transfer is kept if nothing breaks its copy", round, how);
            copies += b.head;
            continue;
        }
        b.hold(kept);
        check(b.head > 0 && kept != restored, "a save is there", b.head);
        check(kept == model, "the last whole transfer is kept", round, how);
        copies += b.head;
    }
    check(b.cd_accesses > 1000, "the CD gets its turns", b.cd_accesses);
    printf("the save memory, seed %d: %ld clocks, %d transfers, %d cut off, %d copies, %ld accesses of the CD's\n",
           seed, b.clocks, saves, cuts, copies, b.cd_accesses);
}
