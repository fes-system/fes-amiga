// SPDX-License-Identifier: GPL-3.0-or-later
// The registers of an A4000's Fat Gary and Ramsey, and what becomes of cycles that nobody
// answers (docs/a4000.md).
#include "Vfat_gary.h"
#include "verilated.h"
#include <cstdint>
#include <cstdio>
#include <cstdlib>

namespace {
constexpr long HZ = 28375160;
Vfat_gary t;
void require(bool ok, const char *what) { if (!ok) { printf("FAILED: %s\n", what); exit(1); } }
void clock(int n = 1) { while (n--) { t.clk = 0; t.eval(); t.clk = 1; t.eval(); } }
// One long word, whose bytes be picks, for a few clocks as the processor's strobe lasts.
void write(uint32_t data, int be, bool version = false) {
    t.sel = t.wr = 1; t.version = version; t.be = be; t.wdata = data;
    clock(4);
    t.sel = t.wr = 0;
    clock();
}
uint32_t read(bool version = false) {
    t.sel = 1; t.wr = 0; t.version = version; t.be = 15;
    clock(4);
    const uint32_t data = t.rdata;
    t.sel = 0;
    clock();
    return data;
}
enum { DONE = 1, BERR = 2 };
// How such a cycle ends, and after how many clocks.
int lose(long &clocks, long most) {
    t.lost = 1;
    for (clocks = 0; clocks < most; clocks++) {
        t.clk = 0; t.eval();
        if (t.done || t.berr) break;
        clock();
    }
    const int how = t.done * DONE + t.berr * BERR;
    clock(3);
    require(t.done * DONE + t.berr * BERR == how, "the answer doesn't stay until the cycle ends");
    t.lost = 0;
    clock();
    require(!t.done && !t.berr, "the answer stays after its cycle");
    return how;
}
void reset() { t.rst = 1; clock(4); t.rst = 0; clock(); }
}

int main() {
    long clocks;
    reset();
    require(read() == 0x7f7fff08, "the registers after power has come on");
    require(read(true) == 0x7f7fff0f, "Ramsey's version");
    write(0xffffff5a, 1);
    require(read() == 0x7f7fff5a, "only Ramsey's control should change");
    write(0, 15, true);
    require(read() == 0x7f7fff5a, "a write to the version changes something");
    reset();
    require(read() == 0x7f7fff08, "a reset is not a cold start, and doesn't end one");
    write(0xffffffff, 2);
    require(read() == 0x7f7f7f08, "any write ends the cold start");
    reset();
    require(read() == 0x7f7f7f08, "a reset sets the cold start bit");

    require(lose(clocks, HZ) == DONE && labs(clocks - HZ * 9 / 1000000) <= 1, "9 us, and an answer");
    write(0x80000000, 8);
    require(read() == 0xff7f7f08, "the bus error bit");
    require(lose(clocks, HZ) == BERR && labs(clocks - HZ / 4) <= 1, "250 ms, and a bus error");
    require(lose(clocks, 1000) == 0, "a short cycle that ends by itself");
    require(lose(clocks, HZ) == BERR && labs(clocks - HZ / 4) <= 1, "the time should start anew");
    write(0x00800000, 4);
    require(read() == 0xffff7f08, "the bit against both");
    require(lose(clocks, HZ / 2) == 0, "it should never end");
    write(0, 8);
    require(lose(clocks, HZ / 2) == 0, "it should never end with an answer either");
    reset();
    require(lose(clocks, HZ) == DONE, "a reset should bring the answers back");
    printf("Fat Gary: ok\n");
}
