// SPDX-License-Identifier: GPL-3.0-or-later
// The hard disk as a driver sees it: ata_drive.sv behind bus cycles of the
// 68000's length, against a disk of the bench's that answers after a random
// delay. Every sector that crosses the port is compared with the bench's copy.
//   ata_tb [--count N] [--seed N]
#include "Vata_drive.h"
#include "verilated.h"
#include <cstdint>
#include <cstdio>
#include <cstdlib>
#include <cstring>
#include <memory>
#include <random>
#include <string>
#include <vector>

static int failures = 0;
#define CHECK(ok, ...) do { if (!(ok)) { printf("FAILED line %d: ", __LINE__); printf(__VA_ARGS__); puts(""); \
    if (++failures > 20) exit(1); } } while (0)

enum { ERROR = 1, FEATURES = 1, COUNT, NUMBER, LOW, HIGH, DEVICE, STATUS, COMMAND = 7 };
enum { ERR = 1, DRQ = 8, DRDY = 0x40, BSY = 0x80, ABRT = 4, IDNF = 0x10, UNC = 0x40 };

struct Bench {
    VerilatedContext context;
    std::unique_ptr<Vata_drive> t;
    std::mt19937 random;
    std::vector<uint8_t> disk;
    int cylinders, heads, spt;
    long clocks = 0;
    // The disk's side.
    int wait = -1, word = 0;
    uint32_t lba = 0;
    bool writing = false, fail = false;
    uint32_t bad_sector = ~0u;                              // reads and writes of it fail
    int stores = 0;

    Bench(int seed, int c, int h, int s, int extra) : random(seed), cylinders(c), heads(h), spt(s) {
        context.randReset(2); context.randSeed(seed);
        t.reset(new Vata_drive(&context));
        disk.resize((size_t(c) * h * s + extra) * 512);
        for (auto &b : disk) b = random();
        t->clk = 0; t->rst = 1; t->ide_cs_n = 3; t->ide_addr = 0; t->ide_rd = t->ide_wr = 0; t->ide_wdata = 0;
        t->present = 1; t->sectors = disk.size() / 512; t->cylinders = c; t->heads = h; t->spt = s;
        t->disk_done = t->disk_error = 0; t->buf_addr = 0; t->buf_we = 0; t->buf_wdata = 0; t->frozen = 0;
        run(5); t->rst = 0;
    }
    int rnd(int n) { return random() % n; }

    void step() {
        t->clk = 0; t->eval();
        // Sample, then the edge, then what changes after it.
        const bool req = t->disk_req, we = t->disk_we;
        const uint32_t at = t->disk_lba;
        const uint16_t q = t->buf_rdata;
        const bool was_done = t->disk_done;
        t->clk = 1; t->eval();
        clocks++;
        t->disk_done = 0; t->disk_error = 0; t->buf_we = 0;
        if (was_done || !req) wait = -1;
        else if (wait < 0) { wait = rnd(600); word = 0; lba = at; writing = we; }
        else if (wait > 0) wait--;
        else {
            CHECK(lba < disk.size() / 512, "sector %u is beyond the disk", lba);
            CHECK(at == lba && we == writing, "the request changed while it was out");
            if (lba == bad_sector) { t->disk_done = 1; t->disk_error = 1; }
            else if (!writing) {
                if (word == 256) t->disk_done = 1;
                else {
                    const uint8_t *p = &disk[size_t(lba) * 512 + word * 2];
                    t->buf_we = 1; t->buf_addr = word++; t->buf_wdata = p[0] << 8 | p[1];
                }
            } else {                                        // the word of an address comes a clock later
                if (word >= 2) {
                    uint8_t *p = &disk[size_t(lba) * 512 + (word - 2) * 2];
                    p[0] = q >> 8; p[1] = q;
                }
                if (word == 257) { t->disk_done = 1; stores++; }
                else t->buf_addr = word < 256 ? word : 255;
                word++;
            }
        }
        t->eval();
    }
    void run(int n) { while (n--) step(); }

    // Bus cycles: a strobe of 8 to 20 clocks.
    uint16_t rd(int reg, bool control = false) {
        t->ide_cs_n = control ? 1 : 2; t->ide_addr = reg; run(2);
        t->ide_rd = 1; run(8 + rnd(12));
        const uint16_t v = t->ide_rdata;
        t->ide_rd = 0; run(1); t->ide_cs_n = 3; run(3 + rnd(8));
        return v;
    }
    void wr(int reg, uint16_t v, bool control = false) {
        t->ide_cs_n = control ? 1 : 2; t->ide_addr = reg; t->ide_wdata = v; run(2);
        t->ide_wr = 1; run(4 + rnd(8));
        t->ide_wr = 0; run(1); t->ide_cs_n = 3; t->ide_wdata = random(); run(3 + rnd(8));
    }
    uint8_t reg(int r) { return rd(r) >> 8; }
    void reg(int r, uint8_t v) { wr(r, v << 8 | 0x55); }
    uint8_t alternate() { return rd(6, true) >> 8; }
    void control(uint8_t v) { wr(6, v << 8, true); }

    void irq(bool expected, const char *when) { CHECK(t->ide_irq == expected, "interrupt %d %s", t->ide_irq, when); }
    // Waits for the interrupt, looks at the status and so takes the interrupt back.
    uint8_t wait_irq() {
        for (int i = 0; !t->ide_irq; i++) { if (i > 1000000) { CHECK(false, "no interrupt"); break; } step(); }
        CHECK(t->ide_irq && !(alternate() & BSY), "BSY with the interrupt");
        irq(true, "after the alternate status");
        const uint8_t s = reg(STATUS);
        irq(false, "after the status");
        return s;
    }
    uint8_t ready() {
        for (int i = 0; i < 100000; i++) { const uint8_t s = alternate(); if (!(s & BSY)) return s; }
        CHECK(false, "always busy"); return 0xff;
    }
    void address(uint32_t at, int count, bool chs) {
        reg(COUNT, count);
        if (chs) {
            reg(NUMBER, at % spt + 1); reg(DEVICE, 0xa0 | at / spt % heads);
            reg(LOW, at / spt / heads); reg(HIGH, at / spt / heads >> 8);
        } else { reg(NUMBER, at); reg(LOW, at >> 8); reg(HIGH, at >> 16); reg(DEVICE, 0xe0 | at >> 24); }
    }
    uint32_t where(bool chs) {
        const uint32_t n = reg(NUMBER), c = reg(LOW) | reg(HIGH) << 8, h = reg(DEVICE) & 15;
        return chs ? (c * heads + h) * spt + n - 1 : h << 24 | c << 8 | n;
    }

    void transfer(bool write, uint32_t at, int count, int block, bool chs) {
        std::vector<uint8_t> data(count * 512);
        for (auto &b : data) b = random();
        address(at, count, chs);
        reg(COMMAND, write ? block ? 0xc5 : 0x30 : block ? 0xc4 : 0x20);
        const int each = block ? block : 1;
        for (int done = 0; done < count;) {
            const int now = std::min(each, count - done);
            uint8_t s;
            if (write && !done) { s = ready(); irq(false, "before a write's first block"); }
            else s = wait_irq();
            CHECK((s & (BSY | DRQ | ERR)) == DRQ, "status %02x before block %d of a %s", s, done, write ? "write" : "read");
            for (int i = 0; i < now * 256; i++) {
                const size_t p = (size_t(done) * 256 + i) * 2;
                if (write) wr(0, data[p] << 8 | data[p + 1]);
                else {
                    const uint16_t v = rd(0), e = disk[at * 512 + p] << 8 | disk[at * 512 + p + 1];
                    CHECK(v == e, "sector %u word %d reads %04x instead of %04x", at + done, i, v, e);
                }
            }
            done += now;
        }
        uint8_t s;
        if (write) s = wait_irq(); else { run(20); irq(false, "after a read"); s = reg(STATUS); }
        CHECK(s == 0x50, "status %02x at the end", s);
        CHECK(where(chs) == at + count - 1, "the task file shows sector %u, not %u", where(chs), at + count - 1);
        CHECK(reg(COUNT) == 0, "sectors left: %d", reg(COUNT));
        if (write) CHECK(!memcmp(&disk[size_t(at) * 512], data.data(), data.size()), "%d sectors at %u arrived changed", count, at);
    }
    void command(uint8_t c, uint8_t error, const char *name) {
        reg(COMMAND, c);
        const uint8_t s = wait_irq();
        CHECK(!!(s & ERR) == !!error && !(s & DRQ), "%s: status %02x", name, s);
        if (error) CHECK(reg(ERROR) == error, "%s: error %02x", name, reg(ERROR));
    }
    std::vector<uint16_t> identify() {                      // in IDE's own byte order
        std::vector<uint16_t> w;
        reg(DEVICE, 0xa0); reg(COMMAND, 0xec);
        const uint8_t s = wait_irq();
        CHECK(s & DRQ, "IDENTIFY: status %02x", s);
        for (int i = 0; i < 256; i++) { const uint16_t v = rd(0); w.push_back(v >> 8 | v << 8); }
        CHECK(reg(STATUS) == 0x50, "status after IDENTIFY");
        return w;
    }
    void signature(const char *when) {
        const int e = reg(ERROR), c = reg(COUNT), n = reg(NUMBER), l = reg(LOW), h = reg(HIGH), d = reg(DEVICE);
        CHECK(e == 1 && c == 1 && n == 1 && !l && !h && !(d & 15), "signature after %s: %02x %02x %02x %02x %02x %02x",
              when, e, c, n, l, h, d);
    }
};

int main(int argc, char **argv) {
    int count = 150, seed = 1;
    for (int i = 1; i + 1 < argc; i += 2)
        if (!strcmp(argv[i], "--count")) count = atoi(argv[i + 1]);
        else if (!strcmp(argv[i], "--seed")) seed = atoi(argv[i + 1]);
        else return 2;
    Bench b(seed, 130, 5, 17, 300);                         // 300 sectors that CHS doesn't reach
    const uint32_t all = b.disk.size() / 512, chs = 130 * 5 * 17;
    CHECK(b.alternate() & BSY, "not busy after reset");
    CHECK(b.ready() == 0x50, "not ready");
    b.signature("reset");

    auto id = b.identify();
    CHECK(id[1] == 130 && id[3] == 5 && id[6] == 17, "geometry %d %d %d", id[1], id[3], id[6]);
    CHECK((id[60] | id[61] << 16) == int(all), "LBA capacity");
    CHECK((id[57] | id[58] << 16) == int(chs) && id[59] == 0 && id[49] == 0x200, "words 49 to 59");
    std::string model;
    for (int i = 27; i < 47; i++) { model += char(id[i] >> 8); model += char(id[i]); }
    CHECK(model.substr(0, 19) == "FES Amiga hard disk", "model '%s'", model.c_str());

    b.reg(COUNT, 3); b.command(0xc6, ABRT, "SET MULTIPLE 3");
    b.command(0xc4, ABRT, "READ MULTIPLE without a block size");
    b.reg(COUNT, 32); b.command(0xc6, ABRT, "SET MULTIPLE 32");

    int block = 0;
    for (int i = 0; i < count; i++) {
        if (i % 10 == 0) {
            block = 1 << b.rnd(5);
            b.reg(DEVICE, 0xa0); b.reg(COUNT, block); b.command(0xc6, 0, "SET MULTIPLE");
            CHECK(b.identify()[59] == (0x100 | block), "word 59");
        }
        const bool c = b.rnd(2);
        const int n = i == 5 ? 256 : 1 + b.rnd(i % 7 ? 6 : 40);
        const uint32_t limit = c ? chs : all;
        const uint32_t at = b.rnd(8) ? b.rnd(limit - n) : limit - n;
        b.transfer(b.rnd(2), at, n, b.rnd(2) ? block : 0, c);
    }

    // Errors.
    b.address(all, 1, false); b.command(0x20, IDNF, "a sector beyond the disk");
    b.address(all - 2, 4, false); b.reg(COMMAND, 0x20);
    for (int s = 0; s < 2; s++) { CHECK(b.wait_irq() & DRQ, "no data"); for (int i = 0; i < 256; i++) b.rd(0); }
    CHECK(b.wait_irq() & ERR && b.reg(ERROR) == IDNF, "no error at the end of the disk");
    CHECK(b.where(false) == all && b.reg(COUNT) == 2, "error at %u, %d left", b.where(false), b.reg(COUNT));
    b.address(5, 1, true); b.reg(NUMBER, 0); b.command(0x20, IDNF, "sector 0");
    b.reg(NUMBER, 18); b.command(0x20, IDNF, "sector 18 of 17");
    b.reg(NUMBER, 1); b.reg(DEVICE, 0xa5); b.command(0x20, IDNF, "head 5 of 5");
    b.bad_sector = 77;
    b.address(77, 1, false); b.command(0x20, UNC, "a bad sector");
    b.address(77, 1, false); b.reg(COMMAND, 0x30); b.ready();
    for (int i = 0; i < 256; i++) b.wr(0, 0);
    CHECK(b.wait_irq() & ERR && b.reg(ERROR) == ABRT, "a failed write");
    b.bad_sector = ~0u;
    b.address(all - 3, 3, false); b.command(0x40, 0, "READ VERIFY");
    b.address(all - 3, 4, false); b.command(0x40, IDNF, "READ VERIFY past the end");
    b.command(0x25, ABRT, "READ DMA EXT"); b.command(0xc8, ABRT, "READ DMA"); b.command(0xa1, ABRT, "IDENTIFY PACKET");
    for (int c : {0x10, 0x70, 0xe0, 0xe1, 0xe7}) { b.address(9, 1, false); b.command(c, 0, "a command without data"); }
    b.reg(COMMAND, 0x90); CHECK(!(b.wait_irq() & DRQ), "DIAGNOSTIC"); b.signature("DIAGNOSTIC");

    // Another translation, and back.
    b.reg(COUNT, 32); b.reg(DEVICE, 0xa7); b.command(0x91, 0, "INITIALIZE DEVICE PARAMETERS");
    b.heads = 8; b.spt = 32;
    id = b.identify(); CHECK(id[55] == 8 && id[56] == 32 && id[6] == 17, "translation in IDENTIFY");
    b.transfer(false, 8 * 32 * 3 + 40, 30, 0, true);
    b.heads = 5; b.spt = 17;

    // No interrupts with nIEN; device 1 is not there.
    b.control(0x02);
    b.address(3, 1, false); b.reg(COMMAND, 0xe7); b.ready(); b.irq(false, "with nIEN");
    b.control(0x00); b.irq(true, "after nIEN"); b.reg(STATUS);
    b.reg(DEVICE, 0xb0); CHECK(b.reg(STATUS) == 0 && b.alternate() == 0, "device 1 has a status");
    b.reg(COMMAND, 0xec); b.run(3000); b.irq(false, "from device 1"); CHECK(b.reg(STATUS) == 0, "device 1 took a command");
    b.reg(DEVICE, 0xa0); CHECK(b.reg(STATUS) == 0x50, "device 0 after device 1");

    // Software reset in the middle of a read.
    b.address(10, 5, false); b.reg(COMMAND, 0x20); b.wait_irq(); for (int i = 0; i < 100; i++) b.rd(0);
    b.control(0x04); CHECK(b.alternate() & BSY, "not busy in SRST"); b.run(5000); CHECK(b.alternate() & BSY, "SRST ended by itself");
    b.control(0x00); CHECK(b.ready() == 0x50, "SRST never ends"); b.signature("SRST");
    b.transfer(true, 100, 4, 0, false);
    // And while a sector is on its way: it arrives, and the command ends with it.
    for (int i = 0; i < 40; i++) {
        const bool write = i & 1, held = i & 2;
        const int stores = b.stores;
        b.address(300, 3, false); b.reg(COMMAND, write ? 0x30 : 0x20);
        if (write) { b.ready(); for (int w = 0; w < 256; w++) b.wr(0, 0x4000 | i); }
        for (int n = 0; !b.t->disk_req && n < 1000; n++) b.step();
        b.run(b.rnd(500));
        const bool out = b.t->disk_req && b.stores == stores;
        b.control(0x04); CHECK(b.alternate() & BSY, "not busy in an SRST during a sector");
        if (held) { b.run(5000); CHECK(!b.t->disk_req && (b.alternate() & (BSY | DRQ)) == BSY, "the command goes on in SRST"); }
        b.control(0x00); CHECK(b.ready() == 0x50, "status after an SRST during a sector");
        b.signature("an SRST during a sector"); b.irq(false, "after an SRST during a sector");
        if (write && out) CHECK(b.stores == stores + 1 && b.disk[300 * 512 + 511] == i, "the sector was cut off");
        b.run(2000); CHECK(!b.t->disk_req && b.alternate() == 0x50, "the command goes on after SRST");
    }

    // Frozen: reads go on, a write waits and is all there or not at all.
    b.t->frozen = 1; b.run(4); CHECK(b.t->fenced, "not fenced at rest");
    b.transfer(false, 20, 3, 0, false);
    const auto before = b.disk; const int stores = b.stores;
    b.address(200, 1, false); b.reg(COMMAND, 0x30); b.ready(); for (int i = 0; i < 256; i++) b.wr(0, 0x1234);
    b.run(5000); CHECK(b.alternate() & BSY && b.stores == stores && b.disk == before && b.t->fenced, "a frozen disk was written");
    b.t->frozen = 0; CHECK(!(b.wait_irq() & ERR) && b.stores == stores + 1 && b.disk[200 * 512] == 0x12, "the write is lost");
    // Freezing while a sector is on its way.
    b.address(201, 1, false); b.reg(COMMAND, 0x30); b.ready(); for (int i = 0; i < 256; i++) b.wr(0, 0x5678);
    for (int i = 0; !b.t->disk_req && i < 100; i++) b.step();
    b.run(3);
    if (b.stores == stores + 1) {
        b.t->frozen = 1; b.step(); CHECK(!b.t->fenced, "fenced with a sector on its way");
        for (int i = 0; !b.t->fenced && i < 5000; i++) b.step();
        CHECK(b.t->fenced && b.stores == stores + 2, "the fence came before the sector");
    }
    b.t->frozen = 0; b.wait_irq();

    // No disk.
    b.t->present = 0; b.run(4);
    CHECK(b.rd(STATUS) == 0x7fff && b.rd(0) == 0x7fff && !b.t->ide_irq, "an empty port answers");
    printf("Hard disk: %d transfers, %d sectors written, %s\n", count, b.stores, failures ? "FAILED" : "all as expected");
    b.t->final();
    return failures != 0;
}
