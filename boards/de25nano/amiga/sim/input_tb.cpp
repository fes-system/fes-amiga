// SPDX-License-Identifier: GPL-3.0-or-later
// amiga_input: every key change arrives once and in order, the mouse's
// quadrature signals carry the counts that went in, and the second pad and the
// mouse take turns in port 0.
#include "Vamiga_input.h"
#include "verilated.h"
#include <cstdint>
#include <cstdio>
#include <cstdlib>
#include <map>
#include <random>
#include <set>

#ifndef CD32
#define CD32 0
#endif

namespace {
int checks = 0, failures = 0;
void check(bool ok, const char *what) {
    checks++;
    if (!ok) { failures++; printf("  failed: %s\n", what); }
}

struct Bench {
    Vamiga_input t;
    std::mt19937 random{1};
    std::map<int, int> state;                 // raw code: pressed, as the Amiga heard it
    int events = 0, repeated = 0, x = 0, y = 0, steps = 0;
    double ready = 1;

    void clock() {
        const int before = quadrature();
        t.key_ready = random() < ready * 4294967296.0;
        t.clk = 0; t.eval();
        t.clk = 1; t.eval();
        if (t.key_valid) {
            events++;
            if (state[t.key_code] == !t.key_up) repeated++;
            state[t.key_code] = !t.key_up;
        }
        const int after = quadrature();
        const int dx = ((after & 3) - (before & 3) + 5) % 4 - 1, dy = ((after >> 2) - (before >> 2) + 5) % 4 - 1;
        x += dx; y += dy; steps += dx != 0;
        check_step |= dx == 2 || dy == 2;
    }
    void run(int n) { while (n--) clock(); }
    // The two counters' low bits as Denise decodes them from the pins.
    int quadrature() const {
        const int j = ~t.joy0_n & 15, xn = (j >> 3 & 1) << 1 | ((j >> 3 ^ j >> 1) & 1),
                  yn = (j >> 2 & 1) << 1 | ((j >> 2 ^ j) & 1);
        return yn << 2 | xn;
    }
    void key(int usage, bool down) {
        const uint32_t bit = 1u << usage % 32;
        t.keys[usage / 32] = down ? t.keys[usage / 32] | bit : t.keys[usage / 32] & ~bit;
    }
    void no_keys() { for (int i = 0; i < 5; i++) t.keys[i] = 0; }
    void mouse(int dx, int dy, int buttons) {
        t.mouse_dx = dx; t.mouse_dy = dy; t.mouse_buttons = buttons; t.mouse_valid = 1;
        clock();
        t.mouse_valid = 0;
    }
    bool check_step = false;
};
}  // namespace

int main(int argc, char **argv) {
    Verilated::commandArgs(argc, argv);
    Bench b;
    b.no_keys();
    b.t.pads = 0; b.t.mouse_valid = 0; b.t.mouse_dx = b.t.mouse_dy = 0; b.t.mouse_buttons = 0; b.t.rst = 1;
    b.run(4);
    b.t.rst = 0;
    b.run(1000);
    b.x = b.y = b.steps = 0;
    b.check_step = false;
    check(b.events == 0, "no key event after reset");

    // Usage and raw key code: letters, digits, the keypad, both ends of each row of the table.
    const int known[][2] = {{0x04, 0x20}, {0x1d, 0x31}, {0x1e, 0x01}, {0x27, 0x0a}, {0x28, 0x44}, {0x29, 0x45},
        {0x2c, 0x40}, {0x32, 0x2b}, {0x35, 0x00}, {0x38, 0x3a}, {0x39, 0x62}, {0x3a, 0x50}, {0x43, 0x59}, {0x49, 0x5f},
        {0x4c, 0x46}, {0x4f, 0x4e}, {0x50, 0x4f}, {0x51, 0x4d}, {0x52, 0x4c}, {0x58, 0x43}, {0x59, 0x1d}, {0x61, 0x3f},
        {0x62, 0x0f}, {0x63, 0x3c}, {0x64, 0x30}, {0x80, 0x63}, {0x81, 0x60}, {0x82, 0x64}, {0x83, 0x66}, {0x85, 0x61},
        {0x86, 0x65}, {0x87, 0x67}};
    for (auto &k : known) {
        b.events = 0; b.state.clear();
        b.key(k[0], true); b.run(300);
        const bool down = b.events == 1 && b.state.count(k[1]) && b.state[k[1]] == 1;
        b.key(k[0], false); b.run(300);
        check(down && b.events == 2 && b.state[k[1]] == 0, "a key's code, once down and once up");
    }
    // Every key that has a code has one of its own, apart from the two that
    // exist twice on a PC keyboard.
    std::set<int> codes;
    int keys = 0;
    for (int usage = 0; usage < 136; usage++) {
        b.events = 0; b.state.clear();
        b.key(usage, true); b.run(300);
        b.key(usage, false); b.run(300);
        if (b.events) { keys++; codes.insert(b.state.begin()->first); }
    }
    printf("%d keys send %d codes\n", keys, int(codes.size()));
    check(keys == int(codes.size()) + 2, "codes used twice: Ctrl and right Amiga only");

    // A keyboard that is often busy still hears every change.
    b.ready = 0.05; b.events = b.repeated = 0; b.state.clear();
    std::map<int, int> down;
    int changes = 0;
    for (int i = 0; i < 400; i++) {
        const int usage = 0x04 + b.random() % 0x40;     // A to F10
        b.key(usage, down[usage] ^= 1); changes++;
        b.run(3000);
    }
    printf("%d changes, %d events\n", changes, b.events);
    check(b.events == changes && b.repeated == 0, "every change arrives once");
    b.ready = 1;
    b.no_keys();
    b.run(1000);
    bool up = true;
    for (auto &s : b.state) up &= !s.second;
    check(up, "every key is up again");

    // The mouse. 100 reports of up to 40 counts, one per 8 ms.
    int want_x = 0, want_y = 0;
    for (int i = 0; i < 100; i++) {
        const int dx = int(b.random() % 41) - 20, dy = int(b.random() % 41) - 20;
        want_x += dx; want_y += dy;
        b.mouse(dx, dy, 0);
        b.run(227000);
    }
    b.run(600000);
    printf("mouse: sent %d, %d and received %d, %d\n", want_x, want_y, b.x, b.y);
    check(b.x == want_x && b.y == want_y, "the mouse arrives where the counts say");
    check(!b.check_step, "the counters never jump");
    // A flick of 3000 counts: a frame may carry 127 at most.
    b.x = b.steps = 0;
    for (int i = 0; i < 30; i++) b.mouse(100, 0, 1);
    b.run(567504);
    check(b.steps > 100 && b.steps < 127, "movement in one frame fits a signed byte");
    check((b.t.fire0_n & 3) == 2, "left button");
    const int first = b.x;
    b.run(567504);
    check(b.x > first && b.x <= 130, "a flick is over within two frames");
    const int over = b.x;
    b.run(4 * 567504);
    check(b.x == over, "the pointer stops when the hand does");

    // Pads: up, down, left, right, buttons.
    b.t.pads = 0x0011; b.run(4);
    check(b.t.joy1_n == 0xe && b.t.fire1_n == 2, "pad 0 up and first button in port 1");
    b.t.pads = 0x0028; b.run(4);
    check(b.t.joy1_n == 0x7 && b.t.fire1_n == 1, "pad 0 right and second button in port 1");
    b.t.pads = 0x1400; b.run(4);
    check(b.t.joy0_n == 0xb && b.t.fire0_n == 2, "pad 1 left and first button take port 0");
    b.t.pads = 0; b.run(4);
    check(b.t.joy0_n == 0xf && b.t.fire0_n == 3, "pad 1 keeps port 0 when released");
    b.mouse(0, 0, 2); b.run(4);
    check(b.t.fire0_n == 1, "a mouse report takes port 0 back");
    // A CD32's pads: {play, left, right, green, yellow, red, blue}. Select shifts.
    b.t.pads = 0x00b1; b.run(4);
    check(b.t.pad1 == 0x43 && !b.t.pad_in_port0, "play, red and blue on pad 0");
    b.t.pads = 0x007d; b.run(4);
    check(b.t.pad1 == 0x3c, "Select makes them the other four");
    check(b.t.joy1_n == (CD32 ? 0xe : 0x2), "Select takes left and right away from a CD32's directions only");
    b.t.pads = 0x8000; b.run(4);
    check(b.t.pad0 == 0x40 && b.t.pad_in_port0 == CD32, "play on pad 1 takes port 0 on a CD32");
    printf("Input: %d checks, %d failed\n", checks, failures);
    return failures != 0;
}
