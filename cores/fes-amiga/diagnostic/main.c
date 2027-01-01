// SPDX-License-Identifier: GPL-3.0-or-later
// Diagnostic ROM for the FES Amigas. It takes the place of Kickstart, tests every
// chip through its registers, shows what it finds, and then lets you try the
// mouse, joystick, keyboard and sound. The results also leave through the
// serial port at 115200 baud, and struct report in chip RAM tells a simulator.
//
// Times are measured in cycles of the E clock, a tenth of the CPU clock. What
// the tests expect comes from the Hardware Reference Manual and the 68000's
// instruction times, so it holds for a real A500 with a 68000 and OCS chips.
typedef unsigned char u8;
typedef unsigned short u16;
typedef unsigned long u32;
typedef signed char s8;
typedef short s16;
typedef long s32;

#include "font.h"

extern const u32 image_end[];                       // start.S and link.ld
extern u32 spin(u32 rounds), slow_ram(const u32 *pattern), lost(u32 address);

#define REG(offset) (*(volatile u16 *)(0xdff000 + (offset)))
#define PTR(offset) (*(volatile u32 *)(0xdff000 + (offset)))
#define CIAA(r) (*(volatile u8 *)(0xbfe001 + (r) * 0x100))
#define CIAB(r) (*(volatile u8 *)(0xbfd000 + (r) * 0x100))
enum {
    DMACONR = 0x002, VPOSR = 0x004, VHPOSR = 0x006, JOY0DAT = 0x00a, JOY1DAT = 0x00c, CLXDAT = 0x00e,
    POTGOR = 0x016, SERDATR = 0x018, INTENAR = 0x01c, INTREQR = 0x01e, DSKPT = 0x020, DSKLEN = 0x024,
    VPOSW = 0x02a, SERDAT = 0x030, SERPER = 0x032, POTGO = 0x034, BLTCON0 = 0x040, BLTCON1 = 0x042,
    BLTAFWM = 0x044, BLTALWM = 0x046, BLTCPT = 0x048, BLTBPT = 0x04c, BLTAPT = 0x050, BLTDPT = 0x054,
    BLTSIZE = 0x058, BLTCMOD = 0x060, BLTBMOD = 0x062, BLTAMOD = 0x064, BLTDMOD = 0x066, BLTCDAT = 0x070,
    BLTBDAT = 0x072, BLTADAT = 0x074, DSKSYNC = 0x07e, COP1LC = 0x080, COP2LC = 0x084, COPJMP1 = 0x088,
    COPJMP2 = 0x08a, DIWSTRT = 0x08e, DIWSTOP = 0x090, DDFSTRT = 0x092, DDFSTOP = 0x094, DMACON = 0x096,
    CLXCON = 0x098, INTENA = 0x09a, INTREQ = 0x09c, ADKCON = 0x09e, AUDIO = 0x0a0, BPLPT = 0x0e0,
    BPLCON0 = 0x100, BPLCON1 = 0x102, BPLCON2 = 0x104, BPL1MOD = 0x108, BPL2MOD = 0x10a, SPRPT = 0x120,
    COLOR = 0x180,
    BLTCON0L = 0x05a, BLTSIZV = 0x05c, BLTSIZH = 0x05e, DENISEID = 0x07c           // ECS
};
enum { PRA, PRB, DDRA, DDRB, TALO, TAHI, TBLO, TBHI, TODLO, TODMID, TODHI, SDR = 12, ICR, CRA, CRB };
enum { SET = 0x8000, MASTER = 0x200, BITPLANES = 0x100, COPPER = 0x80, BLITTER = 0x40, SPRITES = 0x20, DISK = 0x10 };
enum { DSKBLK = 0x02, SOFT = 0x04, PORTS = 0x08, COPER = 0x10, VERTB = 0x20, BLIT = 0x40, DSKSYN = 0x1000, EXTER = 0x2000 };

// Chip RAM above the variables and the stack.
enum {
    TEXT = 0x10000, TEXT_PLANE = 0x2800,            // two planes of 640 x 128
    RAINBOW = 0x15000, RAINBOW_PLANE = 480,         // six planes of 320 x 12
    BARS = 0x15c00,                                 // six planes of one line
    LETTERS = 0x15e00, LETTER_SIZE = 0x80,          // eight sprites
    WAVE = 0x16200,                                 // one period of a tone
    LIST = 0x16400, TEST_LIST = 0x17400, TEST_LINE = 0x17800, TEST_SPRITE = 0x17900,
    TRACK = 0x18000, TRACK_WORDS = 0x1900,
    WORK = 0x1c000
};

struct report {
    u32 magic;                                      // 'DONE' or 'TRAP' at the end
    u16 tests, failed;
    u8 result[32];
};
#define REPORT ((volatile struct report *)0x400)
enum { FAILED, PASSED, ABSENT };
enum { WHITE = 1, GREEN, RED };

static u16 ntsc, ecs, aga;                          // ecs: Agnus is ECS or later; aga: an A1200, CD32 or A4000, with a 68EC020
static u16 card;                                    // or with a 68030: the A1200's card, or an A4000
static u16 fes_cpu;                                 // the card has FES's fast 680x0 instead
static u16 a4000;
static u16 fpu_found;                               // and its FPU: 1, or 2 if that gets something wrong
extern u32 fpu(void), fpu040(void);

// The compiler calls these for arrays and structures.
void *memset(void *to, int c, u32 n) { for (u8 *p = to; n--;) *p++ = c; return to; }
void *memcpy(void *to, const void *from, u32 n) { const u8 *q = from; for (u8 *p = to; n--;) *p++ = *q++; return to; }

// Text: a line is put together first, then shown and sent. -------------------------------------------
static char line[80], *end = 0;

static void begin(void) { end = line; *end = 0; }
static void add(const char *s) { while (*s) *end++ = *s++; *end = 0; }
static void add_dec(u32 v) {
    static const u32 tens[] = {1000000000, 100000000, 10000000, 1000000, 100000, 10000, 1000, 100, 10, 1};
    u16 begun = 0;
    for (u16 i = 0; i < 10; i++) {
        char digit = '0';
        while (v >= tens[i]) { v -= tens[i]; digit++; }
        begun |= digit != '0' || i == 9;
        if (begun) *end++ = digit;
    }
    *end = 0;
}
static void add_hex(u32 v, u16 digits) {
    end += digits; *end = 0;
    for (char *p = end; digits--; v >>= 4) *--p = "0123456789ABCDEF"[v & 15];
}

static void show(u16 x, u16 y, u16 color, const char *s) {
    for (; *s; x++, s++) {
        const u8 *glyph = font[*s - 32];
        u8 *p = (u8 *)(TEXT + y * 640UL + x);
        for (u16 i = 0; i < 8; i++, p += 80) {
            p[0] = color & 1 ? glyph[i] : 0;
            p[TEXT_PLANE] = color & 2 ? glyph[i] : 0;
        }
    }
}
static void send(const char *s) {
    for (; *s; s++) {
        while (!(REG(SERDATR) & 0x2000)) {}
        REG(SERDAT) = 0x100 | *s;
    }
}

// Time and interrupts. ------------------------------------------------------------------------------------
// CIA B's timer B counts the underflows of timer A, which counts E cycles. A byte that
// changes on the way is taken from the side on which the one below it was read, not by
// reading again: this has to take the same time whenever it is called.
static u32 now(void) {
    const u8 b0 = CIAB(TBLO), c0 = CIAB(TAHI), d = CIAB(TALO), c1 = CIAB(TAHI), b1 = CIAB(TBLO);
    u8 a = CIAB(TBHI);
    const u8 c = d & 0x80 ? c1 : c0, b = c & 0x80 ? b1 : b0;
    if (b == 0 && b1 == 0xff) a++;
    return ~((u32)a << 24 | (u32)b << 16 | (u16)(c << 8 | d));
}
static u32 lag, irq_lag;                            // what now() takes, and an interrupt until it has the time
static u32 since(u32 t) { return now() - t - lag; }
static u16 near(u32 value, u32 expected, u16 tolerance) { return value + tolerance - expected <= 2 * tolerance; }
static u16 div16(u32 a, u16 b) { asm("divu.w %1,%0" : "+d"(a) : "d"(b)); return a; }

static inline void irq_off(void) { asm volatile("move.w #0x2700,%%sr" : : : "memory"); }
static inline void irq_on(void) { asm volatile("move.w #0x2000,%%sr" : : : "memory"); }
static inline void sleep(void) { asm volatile("stop #0x2000" : : : "memory"); }

static volatile u16 ticks;                          // frames
static volatile u16 seen;                           // sources served since this was last cleared
static volatile u16 served[8], n_served;            // and their levels, in order
static volatile u16 timed;                          // sources that leave the time in stamp
static volatile u32 stamp;
static volatile u16 beam;                           // VHPOSR at the last Copper interrupt
static volatile u16 blocks[4];                      // audio interrupts of each channel
static volatile u8 icr_a, icr_b;                    // CIA requests since they were last cleared
static volatile u16 key, keys;                      // last code from the keyboard, and how many
static u16 volume[4], tune;

static void sound(void);

static void keyboard(void) {
    const u8 raw = ~CIAA(SDR);                      // active low, the up/down bit arrives last
    key = raw >> 1 | (raw & 1) << 7; keys++;
    CIAA(CRA) |= 0x40;                              // the answer: KDAT low for 85 us or more
    const u32 t = now();
    while (now() - t < 70) {}
    CIAA(CRA) &= ~0x40;
}

void irq(u32 level) {
    static const u16 sources[7] = {0, 0x0007, 0x0008, 0x0070, 0x0780, 0x1800, 0x2000};
    const u16 here = REG(VHPOSR), bits = REG(INTREQR) & REG(INTENAR) & sources[level];
    if (bits & timed) stamp = now();
    if (bits & COPER) beam = here;
    if (level == 2) {
        const u8 icr = CIAA(ICR);
        icr_a |= icr;
        if (icr & 8) keyboard();
    }
    if (level == 6) icr_b |= CIAB(ICR);
    REG(INTREQ) = bits;
    seen |= bits;
    if (n_served < 8) served[n_served++] = level;
    if (level == 4)
        for (u16 i = 0; i < 4; i++) blocks[i] += bits >> (7 + i) & 1;
    if (bits & VERTB) { ticks++; sound(); }
}

static void wait_frame(void) { const u16 t = ticks; while (ticks == t) sleep(); }
// Waits for any of these sources. Returns 0 if none came in half a second.
static u16 wait_for(u16 sources) {
    const u16 t = ticks;
    while (!(seen & sources)) { if ((u16)(ticks - t) > 25) return 0; sleep(); }
    return 1;
}

static void measure_lags(void) {
    wait_frame();                                   // above the picture, whose DMA would hold up a reading by up to 20 E
    irq_off();
    lag = 0;
    const u32 t = now();
    lag = since(t);
    irq_on();
    wait_frame();                                   // nothing else comes for a while
    timed = SOFT; seen = 0; REG(INTENA) = SET | SOFT;
    const u32 u = now();
    REG(INTREQ) = SET | SOFT;
    wait_for(SOFT);
    irq_lag = stamp - u;
    timed = 0; REG(INTENA) = SOFT;
}

void trapped(u32 vector, const u16 *frame) {
    begin(); add("Exception "); add_dec(vector); add(" with stack");
    for (u16 i = 0; i < 7; i++) { add(" "); add_hex(frame[i], 4); }
    show(1, 11, RED, line); send(line); send("\r\n");
    REPORT->magic = 0x54524150;
    for (;;) {}
}

// Display: a rainbow in hold-and-modify with eight sprites on it, 16 lines of
// hires text on a shaded background, and all 64 half-brite colours. -------------------------------
static u16 *cop, cop_line;

static void move(u16 reg, u16 value) { *cop++ = reg; *cop++ = value; }
static void move_ptr(u16 reg, u32 value) { move(reg, value >> 16); move(reg + 2, value); }
static void wait_beam(u16 v, u16 h) {
    if (v > 255 && cop_line <= 255) { *cop++ = 0xffdf; *cop++ = 0xfffe; }
    cop_line = v; *cop++ = v << 8 | h | 1; *cop++ = 0xfffe;
}
static void start_list(u32 address) { cop = (u16 *)address; cop_line = 0; }
static void end_list(void) { *cop++ = 0xffff; *cop++ = 0xfffe; }

// One of 96 hues, in 16 levels of brightness.
static u16 hue(u16 h, u16 light) {
    const u16 up = h & 15, down = 15 - up;
    u16 r = 0, g = 0, b = 0;
    switch (h >> 4) {
        case 0: r = 15; g = up; break;
        case 1: r = down; g = 15; break;
        case 2: g = 15; b = up; break;
        case 3: g = down; b = 15; break;
        case 4: r = up; b = 15; break;
        default: r = 15; b = down; break;
    }
    return (u16)(r * light) >> 4 << 8 | (u16)(g * light) >> 4 << 4 | (u16)(b * light) >> 4;
}

static u16 apart(u16 a, u16 b) { return a > b ? a - b : b - a; }

static void draw_rainbow(void) {
    for (u16 row = 0; row < 12; row++) {
        const u16 light = row < 6 ? 5 + 2 * row : 27 - 2 * row;
        u16 *out = (u16 *)(RAINBOW + row * 40);
        u16 r = 0, g = 0, b = 0, h = 0, part = 0, word[6] = {0}, want = hue(0, light);
        for (u16 x = 1; x <= 320; x++) {
            const u16 wr = want >> 8, wg = want >> 4 & 15, wb = want & 15;
            const u16 dr = apart(wr, r), dg = apart(wg, g), db = apart(wb, b);
            u16 code;                               // change the component that is furthest off
            if (dr >= dg && dr >= db) code = 0x20 | (r = wr);
            else if (dg >= db) code = 0x30 | (g = wg);
            else code = 0x10 | (b = wb);
            for (u16 p = 0; p < 6; p++) word[p] = word[p] << 1 | (code >> p & 1);
            if (!(x & 15)) {
                for (u16 p = 0; p < 6; p++) out[p * (RAINBOW_PLANE / 2)] = word[p];
                out++;
            }
            part += 3;                              // 96 hues in 320 pixels
            if (part >= 10) { part -= 10; want = hue(++h, light); }
        }
    }
    u16 *out = (u16 *)BARS, word[6] = {0}, color = 0, wide = 0;
    for (u16 x = 1; x <= 320; x++) {
        for (u16 p = 0; p < 6; p++) word[p] = word[p] << 1 | (color >> p & 1);
        if (!(x & 15)) { for (u16 p = 0; p < 6; p++) out[p * 20] = word[p]; out++; }
        if (++wide == 5) { wide = 0; color++; }
    }
}

static u16 sprite_word(u16 v, u16 h, u16 stop, u16 *ctl) {
    *ctl = stop << 8 | (v >> 8) << 2 | (stop >> 8) << 1 | (h & 1);
    return v << 8 | h >> 1;
}

static u8 gayle, akiko;                             // an A600 or A1200, a CD32
static void draw_letters(void) {
    const char *const title = akiko ? "  CD32  " : a4000 ? " A4000  " : aga ? " A1200  " : gayle ? "FES A600" : ecs ? " A500+  " : "FES A500";
    const u16 top = ntsc ? 55 : 79;
    for (u16 i = 0; i < 8; i++) {
        const u8 *glyph = font[title[i] - 32];
        u16 *p = (u16 *)(LETTERS + i * LETTER_SIZE), above = 0;
        p[0] = sprite_word(top, 0x80 + 96 + 16 * i, top + 25, &p[1]);
        for (u16 y = 0; y < 25; y++) {              // twice as wide, three times as high
            u16 wide = 0;
            if (y < 24)
                for (u16 b = 0, g = glyph[y / 3]; b < 8; b++) if (g >> b & 1) wide |= 3 << 2 * b;
            p[2 + 2 * y] = wide;
            p[3 + 2 * y] = above >> 1 & ~wide;      // the shadow of the line above
            above = wide;
        }
        p[52] = p[53] = 0;
    }
}

static void build_display(void) {
    const u16 top = ntsc ? 44 : 68;                 // 200 lines in the middle of the screen
    draw_rainbow();
    draw_letters();
    start_list(LIST);
    move(BPLCON0, 0x0200); move(BPLCON1, 0); move(BPLCON2, 0x0024);
    move(DIWSTRT, top << 8 | 0x81); move(DIWSTOP, top + 200 << 8 | 0xc1);
    for (u16 i = 0; i < 8; i++) move_ptr(SPRPT + 4 * i, LETTERS + i * LETTER_SIZE);
    for (u16 i = 0; i < 4; i++) move(COLOR + 36 + 8 * i, 0);
    move(COLOR, 0x012);

    move(DDFSTRT, 0x38); move(DDFSTOP, 0xd0);
    for (u16 p = 0; p < 6; p++) move_ptr(BPLPT + 4 * p, RAINBOW + p * RAINBOW_PLANE);
    wait_beam(top - 1, 0xe0);
    move(COLOR, 0); move(BPLCON0, 0x6a00);
    for (u16 y = 0; y < 48; y++) {
        wait_beam(top + y, 0x06);
        const u16 step = (y & 3) == 3 ? 0 : -40;    // every line of the picture four times
        move(BPL1MOD, step); move(BPL2MOD, step);
        if (y >= 11 && y < 35)
            for (u16 i = 0; i < 4; i++) move(COLOR + 34 + 8 * i, 0xfff - (u16)(y - 11 >> 1) * 0x011);
    }
    wait_beam(top + 48, 0x06);
    move(BPLCON0, 0x0200); move(COLOR, 0x012);
    move(DDFSTRT, 0x3c); move(DDFSTOP, 0xd4); move(BPL1MOD, 0); move(BPL2MOD, 0);
    move_ptr(BPLPT, TEXT); move_ptr(BPLPT + 4, TEXT + TEXT_PLANE);
    move(COLOR + 2, 0xeee); move(COLOR + 4, 0x5e5); move(COLOR + 6, 0xf64);

    wait_beam(top + 51, 0xe0);
    move(BPLCON0, 0xa200);
    for (u16 y = 0; y < 16; y++) { wait_beam(top + 52 + 8 * y, 0x06); move(COLOR, 0x012 + (y >> 1)); }
    wait_beam(top + 180, 0x06);
    move(BPLCON0, 0x0200); move(DDFSTRT, 0x38); move(DDFSTOP, 0xd0); move(BPL1MOD, -40); move(BPL2MOD, -40);
    for (u16 p = 0; p < 6; p++) move_ptr(BPLPT + 4 * p, BARS + p * 40);
    for (u16 i = 1; i < 32; i++) move(COLOR + 2 * i, i < 24 ? hue(4 * i, 16) : (u16)(2 * i - 47) * 0x111);
    wait_beam(top + 183, 0xe0);
    move(BPLCON0, 0x6200);
    wait_beam(top + 200, 0x06);
    move(BPLCON0, 0x0200);
    end_list();
}

static void use_list(u32 address) { wait_frame(); PTR(COP1LC) = address; wait_frame(); }

// Tests. Each leaves a detail in line and returns its result. ------------------------------------------
static u16 test_rom(void) {
    u32 sum = 0;
    const u32 *p = (const u32 *)0xfc0000;
    while (p < image_end) { const u32 v = *p++; sum += v; sum += sum < v; }
    add_dec((u32)image_end - 0xfc0000); add(" bytes");
    return sum == 0xffffffff;
}

static u16 blit_wait(void) {
    (void)REG(DMACONR);                             // the first Agnus raises its busy flag late
    while (REG(DMACONR) & 0x4000) {}
    return REG(DMACONR) >> 13 & 1;                  // every result was zero
}

// Before there is a display. The blitter fills every block of 32 KB but the first
// with a value of its own, and only then compares them; the first 512 KB also with
// the complements. Words at all powers of two check the address lines inside a block.
static u32 chip_bad, chip_size;
static void size_chip_ram(void) {
    volatile u16 *const low = (volatile u16 *)0x8000;
    for (chip_size = 0x80000; chip_size < 0x200000; chip_size <<= 1) {
        volatile u16 *const high = low + chip_size / 2;
        for (u16 v = 0x5aa5; ; v = 0xa55a) {        // nothing there, or the same memory again?
            *high = v; *low = ~v;
            if (*high != v) return;
            if (v == 0xa55a) break;
        }
    }
}
static void check_chip_ram(void) {
    size_chip_ram();
    volatile u16 *const m = (volatile u16 *)0x8000;
    m[0] = 0;
    for (u16 i = 1; i < 0x4000; i <<= 1) m[i] = i;
    for (u16 i = 1; i < 0x4000; i <<= 1) if (m[i] != i || m[0]) chip_bad = 0x8000 + 2 * i;
    REG(BLTCON1) = 0; PTR(BLTAFWM) = 0xffffffff; REG(BLTAMOD) = REG(BLTDMOD) = 0;
    for (u16 flip = 0;; flip = 0xffff) {
        const u32 end = flip ? 0x80000 : chip_size;
        u16 value = 0xa5c3 ^ flip;
        for (u32 a = 0x8000; a < end; a += 0x8000, value += 0x1357) {
            REG(BLTCON0) = 0x01f0; REG(BLTADAT) = value; PTR(BLTDPT) = a; REG(BLTSIZE) = 256 << 6;
            blit_wait();
        }
        value = 0xa5c3 ^ flip;
        for (u32 a = 0x8000; a < end; a += 0x8000, value += 0x1357) {
            REG(BLTCON0) = 0x083c; REG(BLTBDAT) = value; PTR(BLTAPT) = a; REG(BLTSIZE) = 256 << 6;
            if (!blit_wait() && !chip_bad) { chip_bad = a; while (*(volatile u16 *)chip_bad == value) chip_bad += 2; }
        }
        if (flip) break;
    }
}
static u16 test_chip_ram(void) {
    if (chip_bad) { add("bad at "); add_hex(chip_bad, 6); } else { add_dec(chip_size >> 10); add(" KB"); }
    return !chip_bad;
}

// Without slow RAM the custom registers repeat above C00000, so an interrupt can be
// switched off at the place of INTENA there. An A600 has nothing in their place.
static u16 registers_at(u32 base) {
    irq_off();
    REG(INTENA) = SET | SOFT;
    *(volatile u16 *)(base + INTENA) = SOFT;
    const u16 repeat = !(REG(INTENAR) & SOFT);
    REG(INTENA) = SOFT;
    irq_on();
    return repeat;
}

// Gayle, the A600's address decoder, has an ID that is read bit by bit. It starts with 1101.
#define GAYLE_ID (*(volatile u8 *)0xde1000)
static void find_gayle(void) {
    u16 id = 0;
    if (registers_at(0xde1000)) return;
    GAYLE_ID = 0;
    for (u16 i = 0; i < 4; i++) id = id << 1 | GAYLE_ID >> 7;
    gayle = id == 13;
}

// Akiko is in a CD32 and says CAFE. An A1200 has nothing in her place, and that reads as ones.
#define AKIKO_ID (*(volatile u16 *)0xb80002)

// Fat Gary and Ramsey, an A4000's address decoder and memory controller. Ramsey has a version.
// An A1200 has nothing there, and that reads as ones.
#define GARY(offset) (*(volatile u8 *)(0xde0000 + (offset)))
enum { NO_ANSWER = 0, NEVER = 1, COLD = 2, RAMSEY = 3, RAMSEY_VERSION = 0x43 };
enum { NOWHERE = 0x10000000 };                      // no board gets this address from us

// What becomes of a cycle that nobody answers: it ends after 9 us, or in a bus error after 250 ms.
// Reading the clock varies by some E, so 100 of the short ones are timed, and 100 reads of
// the empty ROM socket, which answers at once, are taken off.
static u32 hundred(u32 address) {
    const u32 t = now();
    for (u16 i = 0; i < 100; i++) lost(address);
    return since(t);
}
static u16 test_gary(void) {
    irq_off();
    REG(DMACON) = BITPLANES | COPPER | SPRITES;     // the processor would wait for them
    GARY(COLD) = 0; GARY(NEVER) = 0; GARY(RAMSEY) = 0x5a;
    u16 ok = !(GARY(COLD) & 0x80) && !(GARY(NEVER) & 0x80) && GARY(RAMSEY) == 0x5a;
    GARY(RAMSEY) = 0x08;
    GARY(NO_ANSWER) = 0x80;
    const u32 t = now();
    const u32 slow = lost(NOWHERE), error = since(t);
    ok &= GARY(NO_ANSWER) >> 7;
    GARY(NO_ANSWER) = 0;
    const u32 quick = lost(NOWHERE), answer = hundred(NOWHERE) - hundred(0xf00000);
    irq_on();
    wait_frame();
    REG(COPJMP1) = 0; REG(DMACON) = SET | BITPLANES | COPPER | SPRITES;
    add_dec(answer); add(", "); add_dec(error); add(" E");
    // The clock may be 0.04 % off, as a DE25-Nano's is in NTSC, and the times are no closer than that.
    return ok && quick == 0xff && slow == 0x100 && near(answer, 638, 30) && near(error, ntsc ? 178977 : 177345, 200);
}

static u16 test_slow_ram(void) {
    static const u32 pattern[26] = {
        0x00000000, 0xffffffff, 0x5555aaaa, 0x01020408, 0x33cc33cc, 0x0f0ff0f0, 0x80402010, 0x12345678, 0x9abcdef0,
        0x00ff00ff, 0xc3a5695a, 0x7fff8000, 0xe1d2c3b4, 0xffffffff, 0x00000000, 0xaaaa5555, 0xfefdfbf7, 0xcc33cc33,
        0xf0f00f0f, 0x7fbfdfef, 0xedcba987, 0x6543210f, 0xff00ff00, 0x3c5a96a5, 0x80007fff, 0x1e2d3c4b};
    if (a4000) return test_gary();                  // it has no such RAM
    if (gayle || akiko || registers_at(0xc00000)) { add("none"); return ABSENT; }
    u32 bad = slow_ram(pattern);
    if (!bad) bad = slow_ram(pattern + 13);
    if (bad) { add("bad at "); add_hex(bad, 6); } else add("512 KB");
    return !bad;
}

// The 68020's cache is off after a reset. movec %d0,%cacr is not in the 68000's instruction set.
static void cache(u32 on) { asm volatile("move.l %0,%%d0\n\t.word 0x4e7b,0x0002" : : "g"(on) : "d0"); }
// Only a 68030 has a data cache, with bursts: its bits stay set.
enum { CODE = 1, DATA = 0x1100, CLEAR_DATA = 0x0800 };
// The fast 680x0 has a 68040's two bits. What is in its data cache goes to memory before that is off.
#define FAST_DATA 0x80000000
#define FAST_CODE 0x00008000
static void push_cache(void) { asm volatile(".word 0xf4f8" : : : "memory"); }          // cpusha bc
static void find_card(void) {
    u32 bits;
    cache(DATA);
    asm volatile(".word 0x4e7a,0x0002\n\tmove.l %%d0,%0" : "=d"(bits) : : "d0");
    cache(CLEAR_DATA);
    card = bits == DATA;
    cache(FAST_DATA | FAST_CODE);
    asm volatile(".word 0x4e7a,0x0002\n\tmove.l %%d0,%0" : "=d"(bits) : : "d0");
    cache(0);
    fes_cpu = bits == (FAST_DATA | FAST_CODE);
    card |= fes_cpu;
    fpu_found = fes_cpu ? fpu040() : card ? fpu() : 0;
}

// 16 times 40000 rounds of two clocks, at six times the chips' clock, are 5333 E cycles. The calls, with their
// stack in chip RAM, add 10 to 50.
enum { FAST_ROUNDS = 5363 };
static u32 spin_15_times(u32 rounds) { const u32 t = now(); for (u16 i = 0; i < 15; i++) spin(rounds); return t; }
static u16 test_processor(void) {
    irq_off();
    REG(DMACON) = BITPLANES | COPPER;               // where both are busy, reading the clock waits for them
    if (aga) cache(fes_cpu ? FAST_CODE : CODE);
    const u32 rounds = card ? 39999 : 9999, t = fes_cpu ? spin_15_times(rounds) : now();
    spin(rounds);                                   // 10000 rounds of ten clocks, and the call
    if (aga) cache(0);                              // as it was when the lag was measured
    const u32 took = since(t);
    irq_on();
    wait_frame();
    REG(COPJMP1) = 0; REG(DMACON) = SET | BITPLANES | COPPER;
    if (aga) {                                      // six clocks from the cache, twice as many clocks to an E cycle
        // The card needs half the time, so it gets four times the rounds: reading the clock varies by some E.
        const u16 expected = fes_cpu ? FAST_ROUNDS : card ? 5994 : 3006, fast = near(took, expected, fes_cpu ? 32 : card ? 16 : 8);
        if (!fast) { add_dec(took); add(" E, not "); add_dec(expected); }
        else if (fpu_found == 2) { add("the FPU is wrong"); return FAILED; }
        else if (fes_cpu) { add(ntsc ? "171.9 MHz" : "170.2 MHz"); if (fpu_found) add(" and FPU"); }
        else if (card) { add(ntsc ? "28.65 MHz" : "28.37 MHz"); if (fpu_found) add(" and 68882"); } else add(ntsc ? "14.32 MHz" : "14.19 MHz");
        return fast;
    }
    const u16 ok = near(took, 10006, 8);
    if (ok) add(ntsc ? "7.16 MHz" : "7.09 MHz"); else { add_dec(took); add(" E, not 10006"); }
    return ok;
}

static u16 test_frame(void) {
    timed = VERTB;
    wait_frame();
    const u32 t = stamp;
    u16 last = 0;
    for (u16 from = ticks; (u16)(ticks - from) < 2;) {
        const u16 v = (REG(VPOSR) & 1) << 8 | REG(VHPOSR) >> 8;
        if (v > last) last = v;
    }
    const u32 took = stamp - t;                     // two frames
    timed = 0;
    add(ntsc ? "NTSC, " : "PAL, "); add_dec(last + 1); add(" lines");
    if (!near(took, ntsc ? 23933 : 28420, 12)) { begin(); add_dec(took); add(" E in 2 frames"); return FAILED; }
    return last == (ntsc ? 262 : 312);
}

// Time for a request to come from Paula, for a processor faster than the 68000.
static void settle(void) { (void)REG(INTREQR); (void)REG(INTREQR); }

static u16 test_interrupts(void) {
    static const u8 level[14] = {1, 1, 1, 2, 3, 3, 3, 4, 4, 4, 4, 5, 5, 6};
    u16 ok = 1;
    wait_frame();
    irq_off();
    const u16 enabled = REG(INTENAR);
    REG(INTENA) = 0x3fff;
    for (u16 i = 0; i < 14; i++) {
        REG(INTREQ) = 0x3fff; seen = n_served = 0;
        REG(INTENA) = SET | 1 << i; REG(INTREQ) = SET | 1 << i;
        settle();
        irq_on(); irq_off();
        ok &= seen == 1 << i && n_served == 1 && served[0] == level[i];
        REG(INTENA) = 1 << i;
    }
    seen = n_served = 0;                            // all at once: the highest level goes first
    REG(INTENA) = SET | 0x3fff; REG(INTREQ) = SET | 0x3fff;
    settle();
    irq_on(); irq_off();
    ok &= n_served == 6;
    for (u16 i = 0; i < 6; i++) ok &= served[i] == 6 - i;
    REG(INTENA) = 0x3fff; REG(INTREQ) = 0x3fff; REG(INTENA) = SET | enabled;
    irq_on();
    add("6 levels");
    return ok;
}

static u16 test_timers(void) {
    timed = PORTS; icr_a = 0; seen = 0;
    CIAA(CRA) = 0x08; CIAA(ICR) = 0x81;             // one shot: writing the high byte starts it
    CIAA(TALO) = 2000 & 255;
    u32 t = now();
    CIAA(TAHI) = 2000 >> 8;
    while (!(icr_a & 1) && wait_for(PORTS)) seen = 0;
    const u32 one = stamp - t - irq_lag;
    CIAA(ICR) = 0x01; CIAA(ICR) = 0x82; icr_a = 0; seen = 0;
    CIAA(TALO) = 99; CIAA(TAHI) = 0; CIAA(TBLO) = 19; CIAA(TBHI) = 0;
    CIAA(CRB) = 0x59;                               // counts 20 underflows of timer A, once
    t = now();
    CIAA(CRA) = 0x11;
    while (!(icr_a & 2) && wait_for(PORTS)) seen = 0;
    const u32 both = stamp - t - irq_lag;
    CIAA(CRA) = CIAA(CRB) = 0; CIAA(ICR) = 0x03;
    timed = 0;
    add_dec(one); add(", "); add_dec(both); add(" E");
    return near(one, 2000, 20) && near(both, 2000, 20);
}

static u32 events(volatile u8 *lo) {
    const u32 hi = lo[0x200], mid = lo[0x100];
    return hi << 16 | (u16)(mid << 8) | lo[0];
}
static u16 test_events(void) {
    CIAA(CRB) = 0; CIAA(TODHI) = 0; CIAA(TODMID) = 0; CIAA(TODLO) = 0;
    CIAB(TODHI) = 0; CIAB(TODMID) = 0; CIAB(TODLO) = 0;
    wait_frame();
    const u32 l = events(&CIAB(TODLO)), f = events(&CIAA(TODLO));
    for (u16 i = 0; i < 4; i++) wait_frame();
    const u32 lines = events(&CIAB(TODLO)) - l, frames = events(&CIAA(TODLO)) - f;
    const u32 alarm = events(&CIAB(TODLO)) + 50;
    CIAB(CRB) |= 0x80;
    CIAB(TODHI) = alarm >> 16; CIAB(TODMID) = alarm >> 8; CIAB(TODLO) = alarm;
    CIAB(CRB) &= 0x7f;
    (void)CIAB(ICR);                                // the alarm also rings if the counter meets it half written
    seen = icr_b = 0; timed = EXTER;
    const u32 t = now();
    CIAB(ICR) = 0x84;
    const u16 rang = wait_for(EXTER);               // 50 lines of 45 E cycles, less the part that had gone by
    CIAB(ICR) = 0x04; timed = 0;
    const u32 rest = stamp - t - irq_lag;
    add_dec(lines); add(" lines, "); add_dec(frames);
    if (!rang || !(icr_b & 0x04) || !near(rest, 2220, 50)) { begin(); add("alarm after "); add_dec(rest); return FAILED; }
    return near(lines, ntsc ? 4 * 263 : 4 * 313, 1) && frames == 4;
}

static u16 test_copper(void) {
    start_list(TEST_LIST);
    wait_beam(100, 0x40); move(INTREQ, SET | SOFT);
    *cop++ = 0x3201; *cop++ = 0xffff; move(INTREQ, SET | DSKSYN);   // SKIP if the line is 50 or later
    *cop++ = 0xc801; *cop++ = 0xffff; move(INTREQ, SET | DSKBLK);   // SKIP if it is 200 or later
    move_ptr(COP2LC, TEST_LIST + 0x100); move(COPJMP2, 0);
    end_list();
    start_list(TEST_LIST + 0x100);
    wait_beam(120, 0x60); move(INTREQ, SET | COPER);
    end_list();
    use_list(TEST_LIST);
    REG(INTREQ) = SOFT | DSKSYN | DSKBLK;
    seen = 0; REG(INTENA) = SET | COPER;
    wait_for(COPER);
    const u16 flags = REG(INTREQR) & (SOFT | DSKSYN | DSKBLK);
    REG(INTENA) = COPER; REG(INTREQ) = COPER | SOFT | DSKBLK;
    use_list(LIST);
    add("line "); add_dec(beam >> 8); add(" clock "); add_dec(beam & 255);
    // The CPU gets there about 120 colour clocks after the MOVE in clock 98. How soon a
    // 68EC020 does depends on its cache.
    return flags == (SOFT | DSKBLK) && near((beam >> 8) * 227 + (beam & 255), 120 * 227 + 218, aga ? 60 : 8);
}

static u16 random(void) {
    static u16 s;
    if (!s) s = 0x2a5b;
    s ^= s << 7; s ^= s >> 9; s ^= s << 8;
    return s;
}

struct blit { u16 con0, con1, afwm, alwm, data[3], width, height; s16 mod[4]; u8 *at[4]; };     // A, B, C, D

static void hard_blit(const struct blit *b) {
    static const u16 ptr[4] = {BLTAPT, BLTBPT, BLTCPT, BLTDPT}, mod[4] = {BLTAMOD, BLTBMOD, BLTCMOD, BLTDMOD};
    REG(BLTCON0) = b->con0; REG(BLTCON1) = b->con1; REG(BLTAFWM) = b->afwm; REG(BLTALWM) = b->alwm;
    REG(BLTADAT) = b->data[0]; REG(BLTBDAT) = b->data[1]; REG(BLTCDAT) = b->data[2];
    for (u16 i = 0; i < 4; i++) { PTR(ptr[i]) = (u32)b->at[i]; REG(mod[i]) = b->mod[i]; }
    REG(BLTSIZE) = b->height << 6 | (b->width & 63);
}

static u16 shifted(u16 before, u16 word, u16 n, u16 down) {
    return down ? ((u32)word << 16 | before) >> (16 - n) : ((u32)before << 16 | word) >> n;
}

// The same in software. The destination must not overlap the sources.
static u16 soft_blit(const struct blit *b, u8 *to) {
    const u16 down = b->con1 & 2, ash = b->con0 >> 12, bsh = b->con1 >> 12;
    const s16 step = down ? -2 : 2;
    u8 *p[4] = {b->at[0], b->at[1], b->at[2], to};
    u16 a_before = 0, b_before = 0, any = 0, d[3] = {b->data[0], b->data[1], b->data[2]};
    for (u16 y = 0; y < b->height; y++) {
        u16 carry = b->con1 >> 2 & 1;
        for (u16 x = 0; x < b->width; x++) {
            for (u16 i = 0; i < 3; i++) if (b->con0 & 0x800 >> i) { d[i] = *(u16 *)p[i]; p[i] += step; }
            u16 a = d[0];
            if (x == 0) a &= b->afwm;
            if (x == b->width - 1) a &= b->alwm;
            const u16 as = shifted(a_before, a, ash, down), c = d[2];
            const u16 bs = b->con0 & 0x400 ? shifted(b_before, d[1], bsh, down) : d[1];
            a_before = a; b_before = d[1];
            u16 out = 0;
            for (u16 i = 0; i < 8; i++)
                if (b->con0 >> i & 1) out |= (i & 4 ? as : ~as) & (i & 2 ? bs : ~bs) & (i & 1 ? c : ~c);
            any |= out;
            if (b->con1 & 0x18) {
                u16 filled = 0;
                for (u16 bit = 1; bit; bit <<= 1) {
                    const u16 edge = (out & bit) != 0;
                    if (b->con1 & 0x10 ? edge ^ carry : edge | carry) filled |= bit;
                    carry ^= edge;
                }
                out = filled;
            }
            *(u16 *)p[3] = out; p[3] += step;
        }
        for (u16 i = 0; i < 4; i++) if (b->con0 & 0x800 >> i) p[i] += down ? -b->mod[i] : b->mod[i];
    }
    return !any;
}

static u16 same(const u16 *a, const u16 *b, u16 words) {
    while (words--) if (*a++ != *b++) return 0;
    return 1;
}

static u16 test_blits(void) {
    u16 *const source = (u16 *)WORK, *const hard = (u16 *)(WORK + 0x1000), *const soft = (u16 *)(WORK + 0x1400);
    for (u16 i = 0; i < 0x200; i++) source[i] = random();
    for (u16 i = 0; i < 0x200; i++) hard[i] = soft[i] = random();
    u16 good = 0;
    for (u16 n = 0; n < 24; n++) {
        struct blit b;
        const u16 down = random() & 1, r = random(), half = down ? 0x300 : 0x100;
        b.con0 = random() | 0x100;
        b.con1 = down << 1 | (down ? r & 0x1c : 0) | (b.con0 & 0x400 ? random() & 0xf000 : 0);
        b.afwm = random(); b.alwm = random();
        b.width = 1 + (r >> 5) % 6; b.height = 1 + (r >> 8) % 8;
        for (u16 i = 0; i < 4; i++) {
            b.mod[i] = (s16)(random() & 14) - 4;
            b.at[i] = (u8 *)(i == 3 ? hard : source) + half + (random() & 30);
        }
        for (u16 i = 0; i < 3; i++) b.data[i] = random();
        hard_blit(&b);
        const u16 zero = blit_wait();
        const u16 ok = soft_blit(&b, b.at[3] + 0x400) == zero && same(hard, soft, 0x200);
        good += ok;
    }
    add_dec(good); add(" of 24 the same");
    return good == 24;
}

static void soft_line(u16 *m, s16 x, s16 y, s16 x1, s16 y1) {
    const s16 dx = apart(x1, x), dy = apart(y1, y), major = dx > dy ? dx : dy, minor = dx > dy ? dy : dx;
    s16 e = 2 * minor - major;
    for (s16 i = 0; i <= major; i++) {
        m[y * 4 + (x >> 4)] |= 0x8000 >> (x & 15);
        const u16 both = e >= 0;
        e += both ? 2 * minor - 2 * major : 2 * minor;
        if (dx >= dy || both) x += x1 < x ? -1 : 1;
        if (dy > dx || both) y += y1 < y ? -1 : 1;
    }
}

static u16 test_lines(void) {
    u16 *const hard = (u16 *)WORK, *const soft = (u16 *)(WORK + 0x200);       // 64 x 64 pixels each
    for (u16 i = 0; i < 0x100; i++) hard[i] = soft[i] = 0;
    for (u16 n = 0; n < 16; n++) {                                          // twice in every octant
        const s16 a = n & 8 ? 31 : 22, c = n & 8 ? 13 : 3;
        const s16 dx = n & 1 ? c : a, dy = n & 1 ? a : c, x1 = n & 2 ? 32 - dx : 32 + dx, y1 = n & 4 ? 32 - dy : 32 + dy;
        const u16 major = a, minor = c;
        const s16 d = 4 * minor - 2 * major;
        struct blit b = {0x0bca, 1, 0xffff, 0xffff, {0x8000, 0xffff, 0}, 2, major + 1,
                         {4 * minor - 4 * major, 4 * minor, 8, 8}, {(u8 *)(s32)d, 0, 0, 0}};
        b.at[2] = b.at[3] = (u8 *)(hard + 32 * 4 + 2);
        const u16 x_back = n >> 1 & 1, y_back = n >> 2 & 1;
        b.con1 |= (d < 0) << 6 | !(n & 1) << 4 | (n & 1 ? x_back : y_back) << 3 | (n & 1 ? y_back : x_back) << 2;
        hard_blit(&b); blit_wait();
        soft_line(soft, 32, 32, x1, y1);
    }
    add("16 lines");
    return same(hard, soft, 0x100);
}

// Nothing else is on the bus but refresh, which takes four of the 227 slots in
// a line. The difference between two sizes leaves only the words.
static u16 test_blit_speed(void) {
    struct blit b = {0x0ff0, 0, 0xffff, 0xffff, {0, 0, 0}, 32, 0, {0, 0, 0, 0},
                     {(u8 *)WORK, (u8 *)WORK, (u8 *)WORK, (u8 *)WORK + 0x1000}};
    u32 took[2];
    REG(DMACON) = BITPLANES | COPPER | SPRITES;
    wait_frame();
    timed = BLIT;
    for (u16 i = 0; i < 2; i++) {
        b.height = i ? 64 : 32;
        REG(INTREQ) = BLIT; seen = 0; REG(INTENA) = SET | BLIT;
        const u32 t = now();
        hard_blit(&b);
        took[i] = wait_for(BLIT) ? stamp - t : 0;
    }
    timed = 0; REG(INTENA) = BLIT; REG(DMACON) = SET | BITPLANES | COPPER | SPRITES;
    const u32 more = took[1] - took[0];             // for 1024 words of four channels
    if (!near(more, 834, 6)) { add_dec(more); add(" E, not 834"); return FAILED; }
    const u16 rate = div16(ntsc ? 586473 : 581123, more);
    add_dec(rate / 100); add(rate % 100 < 10 ? ".0" : "."); add_dec(rate % 100); add(" MB/s");
    return PASSED;
}

// A bitplane with one pixel, and two sprites with one pixel each. Where the
// chips show them can be read from the collision register.
static u16 test_display(void) {
    enum { X = 100, H = 0x80 + X, V = 100, HEIGHT = 16 };
    u16 *const row = (u16 *)TEST_LINE;
    for (u16 i = 0; i < 20; i++) row[i] = i == X / 16 ? 0x8000 >> X % 16 : 0;
    start_list(TEST_LIST);
    for (u16 i = 0; i < 32; i++) move(COLOR + 2 * i, 0);
    move(BPLCON0, 0x1200); move(BPLCON1, 0); move(DIWSTRT, 0x2c81); move(DIWSTOP, 0xf4c1);
    move(DDFSTRT, 0x38); move(DDFSTOP, 0xd0); move(BPL1MOD, -40);
    move_ptr(BPLPT, TEST_LINE);
    for (u16 i = 0; i < 8; i++) move_ptr(SPRPT + 4 * i, TEST_SPRITE + (i == 0 ? 0 : i == 2 ? 0x80 : 0x100));
    end_list();
    u16 *const sprite = (u16 *)TEST_SPRITE;
    for (u16 i = 0; i < 0x90; i++) sprite[i] = 0;
    for (u16 y = 0; y < HEIGHT; y++) sprite[2 + 2 * y] = sprite[66 + 2 * y] = 0x8000;
    sprite[64] = sprite_word(V, H, V + HEIGHT, &sprite[65]);
    REG(CLXCON) = 0x0041;                           // playfield 1: plane 1 set
    u16 ok = 1;
    use_list(TEST_LIST);
    for (s16 off = -1; off <= 1; off++) {
        wait_frame();
        sprite[0] = sprite_word(V, H + off, V + HEIGHT, &sprite[1]);
        wait_frame(); (void)REG(CLXDAT); wait_frame();
        const u16 hits = REG(CLXDAT);               // sprite 0 and plane 1, sprite 2 and plane 1, both sprites
        add_hex(hits, 4); add(" ");
        ok &= (hits & 0x0206) == (off ? 0x0004 : 0x0206);
    }
    use_list(LIST);
    return ok;
}

// What the Enhanced Chip Set adds to both chips: how they identify themselves, a
// blit wider than 64 words, started by a register of its own, BLTCON0's low byte
// alone, and a super high resolution pixel under a sprite.
static u16 test_ecs(void) {
    enum { X = 100, H = 0x80 + X, V = 100, HEIGHT = 16, WIDE = 150, HIGH = 3 };
    if (!ecs) { add("original chips"); return ABSENT; }
    const u16 agnus = REG(VPOSR) >> 8 & 0x7e, denise = REG(DENISEID) & 0xff;
    add_hex(agnus, 2); add(" "); add_hex(denise, 2);

    u16 *const m = (u16 *)WORK;
    for (u16 i = 0; i < WIDE * HIGH + 2; i++) m[i] = 0x1111;
    REG(BLTCON0) = 0x0100; REG(BLTCON1) = 0; REG(BLTDMOD) = 0; REG(BLTADAT) = 0x5a3c;
    PTR(BLTAFWM) = 0xffffffff; PTR(BLTDPT) = WORK + 2;
    REG(BLTCON0L) = 0xf0;                           // D = A
    REG(BLTSIZV) = HIGH; REG(BLTSIZH) = WIDE;
    blit_wait();
    u16 blit = m[0] == 0x1111 && m[WIDE * HIGH + 1] == 0x1111;
    for (u16 i = 1; i <= WIDE * HIGH; i++) blit &= m[i] == 0x5a3c;
    if (!blit) { add(" blit"); return FAILED; }

    // Two of these pixels take the place of one of the sprite's. Their first word
    // comes out 11 low resolution pixels before the standard window opens.
    u16 *const row = (u16 *)TEST_LINE;
    u16 *const sprite = (u16 *)TEST_SPRITE;
    start_list(TEST_LIST);
    for (u16 i = 0; i < 32; i++) move(COLOR + 2 * i, 0);
    move(BPLCON0, 0x1240); move(BPLCON1, 0); move(DIWSTRT, 0x2c81); move(DIWSTOP, 0xf4c1);
    move(DDFSTRT, 0x38); move(DDFSTOP, 0xd0); move(BPL1MOD, -160);
    move_ptr(BPLPT, TEST_LINE);
    for (u16 i = 0; i < 8; i++) move_ptr(SPRPT + 4 * i, TEST_SPRITE + (i ? 0x80 : 0));
    end_list();
    for (u16 i = 0; i < 0x48; i++) sprite[i] = 0;
    for (u16 y = 0; y < HEIGHT; y++) sprite[2 + 2 * y] = 0x8000;
    sprite[0] = sprite_word(V, H, V + HEIGHT, &sprite[1]);
    REG(CLXCON) = 0x0041;
    u16 hits = 0;
    for (u16 i = 0; i < 80; i++) row[i] = 0;
    use_list(TEST_LIST);
    for (u16 i = 0; i < 3; i++) {                   // before the sprite, on it, and behind it
        const u16 x = 4 * (X + 11) + 2 + 2 * i;
        wait_frame();
        row[x >> 4] = 0x8000 >> (x & 15);
        wait_frame(); (void)REG(CLXDAT); wait_frame();
        hits = hits << 1 | (REG(CLXDAT) >> 1 & 1);
        row[x >> 4] = 0;
    }
    use_list(LIST);
    add(" "); add_hex(hits, 1);
    return denise == (aga ? 0xf8 : 0xfc) && hits == 2;
}

static void tone(u16 channel, u32 wave, u16 words, u16 period, u16 loud) {
    const u16 r = AUDIO + 16 * channel;
    PTR(r) = wave; REG(r + 4) = words; REG(r + 6) = period; REG(r + 8) = loud;
}

static u16 test_audio(void) {
    static const u16 period[4] = {200, 300, 400, 500};
    for (u16 i = 0; i < 4; i++) { tone(i, WAVE, 8, period[i], 0); blocks[i] = 0; }
    wait_frame();
    REG(INTREQ) = 0x0780; REG(INTENA) = SET | 0x0780;
    u32 t = now();
    REG(DMACON) = SET | 15;
    for (u16 i = 0; i < 4; i++) wait_frame();
    irq_off();
    t = since(t);
    u16 ok = 1;
    REG(DMACON) = 15; REG(INTENA) = 0x0780; REG(INTREQ) = 0x0780;
    irq_on();
    // The first interrupt says that the pointer has been taken, the others
    // come 8 words of two samples apart.
    for (u16 i = 0; i < 4; i++) {
        ok &= near(blocks[i], 1 + div16(t * 5, period[i] * 16), 1);
        add(i ? "," : ""); add_dec(blocks[i]);
    }
    return ok;
}

// Everything has left. Between two characters the shift register is empty for a
// moment, but then the buffer is not.
static void sent(void) { while ((REG(SERDATR) & 0x3000) != 0x3000) {} }

static u16 test_serial(void) {
    sent();
    irq_off();
    const u32 t = now();
    send("\r\r\r\r\r\r\r\r");                       // 80 bits of 31 colour clocks
    sent();
    const u32 took = since(t);
    irq_on();
    add("115200 baud");
    // 496 E and the moments between characters. A 68030 leaves nearly none, and its two readings of the
    // time can be a few E closer together than lag says.
    // The fast 680x0 leaves none, and is through before its first reading would be.
    const u16 expected = fes_cpu ? 495 : 507;
    if (!near(took, expected, 17)) { begin(); add_dec(took); add(" E, not "); add_dec(expected); return FAILED; }
    return PASSED;
}

static void pause(u32 cycles) { const u32 t = now(); while (now() - t < cycles) {} }

static u32 plain(const u32 *mfm, u16 longs) {       // odd bits first, then the even ones
    return (mfm[0] & 0x55555555) << 1 | (mfm[longs] & 0x55555555);
}
static u32 checksum(const u32 *mfm, u16 longs) {
    u32 x = 0;
    while (longs--) x ^= *mfm++;
    return x & 0x55555555;
}

static u16 test_drive(void) {
    enum { SELECT = 0x77, STEP = 1, INWARDS = 2 };  // CIA B port B, active low: motor and DF0
    u16 good = 0;
    CIAB(PRB) = 0x7f; CIAB(PRB) = SELECT;
    CIAB(PRB) = SELECT & ~INWARDS & ~STEP; CIAB(PRB) = SELECT & ~INWARDS; pause(13000);
    for (u16 i = 0; i < 90 && CIAA(PRA) & 0x10; i++) { CIAB(PRB) = SELECT & ~STEP; CIAB(PRB) = SELECT; pause(2200); }
    if (CIAA(PRA) & 0x10) { add("no drive"); CIAB(PRB) = 0xff; CIAB(PRB) = 0xf7; CIAB(PRB) = 0xff; return ABSENT; }
    if (!(CIAA(PRA) & 0x04)) { add("no disk"); CIAB(PRB) = 0xff; CIAB(PRB) = 0xf7; CIAB(PRB) = 0xff; return ABSENT; }
    for (u16 i = 0; i < 40 && CIAA(PRA) & 0x20; i++) wait_frame();          // up to speed

    (void)CIAB(ICR); REG(INTREQ) = EXTER;           // two index pulses
    timed = EXTER; CIAB(ICR) = 0x90;
    seen = 0; wait_for(EXTER);
    const u32 first = stamp;
    seen = 0; wait_for(EXTER);
    const u32 turn = stamp - first;
    CIAB(ICR) = 0x10; timed = 0;
    REG(ADKCON) = 0x7f00; REG(ADKCON) = SET | 0x1500; REG(DSKSYNC) = 0x4489;
    REG(INTREQ) = DSKBLK; seen = 0; REG(INTENA) = SET | DSKBLK;
    PTR(DSKPT) = TRACK; REG(DSKLEN) = 0x4000;
    REG(DSKLEN) = 0x8000 | TRACK_WORDS; REG(DSKLEN) = 0x8000 | TRACK_WORDS;
    const u16 came = wait_for(DSKBLK);
    REG(DSKLEN) = 0x4000; REG(INTENA) = DSKBLK;
    CIAB(PRB) = 0xff; CIAB(PRB) = 0xf7; CIAB(PRB) = 0xff;                    // motor off
    if (!came) { add("no data"); return FAILED; }

    const u16 *p = (const u16 *)TRACK, *const last = p + TRACK_WORDS - 542;
    while (p < last) {
        if (*p++ != 0x4489 || *p == 0x4489) continue;
        const u32 *const sector = (const u32 *)p, info = plain(sector, 1);
        if (info >> 16 == 0xff00 && checksum(sector, 10) == plain(sector + 10, 1) &&
            checksum(sector + 14, 256) == plain(sector + 12, 1)) good |= 1 << (info >> 8 & 15);
    }
    u16 count = 0;
    for (u16 i = 0; i < 11; i++) count += good >> i & 1;
    const u16 rpm = turn >> 21 ? 0 : div16(ntsc ? 2684658 : 2660171, turn >> 4);
    add_dec(count); add(" sectors, "); add_dec(rpm); add(" rpm");
    return count == 11 && near(rpm, 300, 6);
}

// Expansion boards. The first one without an address answers at E80000, a nibble
// at a time, and an A4000's at FF000000. Fast RAM goes to 200000, or to 40000000 if it
// is Zorro III, our disk controller to E90000, and any other board is told to be quiet.
#define SLOT(offset) (*(volatile u8 *)((a4000 ? 0xff000000 : 0xe80000) + (offset)))
static u8 board_byte(u16 offset) { return (SLOT(offset) & 0xf0) | SLOT(offset + (a4000 ? 0x100 : 2)) >> 4; }
static u8 megabytes, controller;
static void configure_boards(void) {
    static u16 done;                                // they keep their addresses until RESET
    if (done) return;
    done = 1;
    for (u16 i = 0; i < 8; i++) {
        const u8 type = board_byte(0x00), product = ~board_byte(0x04);
        const u16 manufacturer = ~(board_byte(0x10) << 8 | board_byte(0x14));
        // An empty bus gives itself away: zeros in reserved bytes read as ones, and nobody is manufacturer 0.
        if (!(type & 0x80) || board_byte(0x0c) != 0xff || board_byte(0x38) != 0xff || !manufacturer) return;
        if (!(type & 0x40)) {                       // Zorro III: the 68030 card's, or our board in an A4000
            megabytes = a4000 ? 48 : 64;
            SLOT(0x44) = 0x40;
        } else if (type & 0x20 && !megabytes) {
            const u16 size = type & 7;
            megabytes = size == 0 ? 8 : size == 7 ? 4 : size == 6 ? 2 : 0;
            SLOT(0x4a) = 0; SLOT(megabytes ? 0x48 : 0x4c) = 0x20;
        } else if (manufacturer == 2011 && product == 81) { controller = 1; SLOT(0x4a) = 0x90; SLOT(0x48) = 0xe0; }
        else SLOT(0x4c) = 0;
    }
}

// Returns the first address that is wrong, or 0.
static u32 check_fast_ram(u32 fast_ram, u16 size) {
    volatile u32 *const m = (volatile u32 *)fast_ram;
    const u32 longs = (u32)size << 18;
    u32 bad = 0;
    m[0] = 0;                                       // the address lines
    for (u32 i = 1; i < longs; i <<= 1) m[i] = ~i;
    for (u32 i = 1; i < longs; i <<= 1) if (m[i] != ~i || m[0]) bad = fast_ram + 4 * i;
    for (u32 i = 1; i < 0x800; i++) m[i] = i * 0x01020305;
    for (u32 i = 1; i < 0x800; i++) if (m[i] != i * 0x01020305) bad = fast_ram + 4 * i;
    m[0] = 0x12345678; ((volatile u8 *)m)[1] = 0xab; ((volatile u8 *)m)[2] = 0xcd;
    if (m[0] != 0x12abcd78) bad = fast_ram;
    if (card) {                                     // again in lines of 16 bytes
        cache(fes_cpu ? FAST_DATA : DATA);
        for (u32 i = 1; i < 0x800; i++) if (m[i] != i * 0x01020305) bad = fast_ram + 4 * i;
        if (fes_cpu) push_cache();
        cache(CLEAR_DATA);
        if (fes_cpu) {                               // past its second-level cache of 128 KB, and back
            for (u32 i = 0; i < 0x20000; i++) m[i] = i * 0x01020305;
            for (u32 i = 0; i < 0x20000; i++) if (m[i] != i * 0x01020305) bad = fast_ram + 4 * i;
        }
    }
    return bad;
}
static u16 test_fast_ram(void) {
    if (!megabytes && !a4000) { add("none"); return ABSENT; }
    u32 bad = megabytes ? check_fast_ram(megabytes >= 48 ? 0x40000000 : 0x200000, megabytes) : 0;
    if (a4000) {                                    // and what is on its main board, in the same chip as the other
        volatile u32 *const board = (volatile u32 *)0x40000000, *const main_board = (volatile u32 *)0x07000000;
        if (!bad) bad = check_fast_ram(0x07000000, 16);
        board[0x1000] = 0x89abcdef; main_board[0x1000] = 0x76543210;
        if (board[0x1000] != 0x89abcdef) bad = 0x40004000;
        add("16 + ");
    }
    if (bad) { begin(); add("bad at "); add_hex(bad, card ? 8 : 6); } else { add_dec(megabytes); add(" MB"); }
    return !bad && megabytes;
}

// The drive's registers are bytes at even addresses; the sectors' bytes come in
// the order that they have on the disk. An A600 has them at DA0000, and its Gayle
// keeps the interrupt in DA9000 until it is told to forget it. An A4000 has the bytes at
// DD2022 and the words at DD2020, and nothing to forget or to allow the interrupt.
static u32 ata_base;
#define ATA(offset) (*(volatile u8 *)(ata_base + (offset)))
#define ATA_DATA (*(volatile u16 *)(ata_base & ~2))
#define ATA_IRQ (*(volatile u16 *)(a4000 ? 0xdd3020 : gayle ? 0xda8000 : 0xe9c000))
#define ATA_ENABLE (*(volatile u16 *)(gayle ? 0xdaa000 : 0xe9c000))
#define GAYLE_CHANGE (*(volatile u8 *)0xda9000)
enum { ATA_COUNT = 0x08, ATA_LBA = 0x0c, ATA_DEVICE = 0x18, ATA_COMMAND = 0x1c, ATA_STATUS = 0x1c, ATA_CONTROL = 0x1018 };
// Waits until the drive is done, and for its interrupt. Returns 0 if that never comes or the drive reports an error.
static u16 ata_step(u8 expected) {
    const u32 t = now();
    while (!(ATA_IRQ & 0x8000)) if (now() - t > 700000) return 0;
    REG(INTREQ) = PORTS;                            // the interrupt stays until the status is read
    const u16 asked = REG(INTREQR) & PORTS;
    const u8 status = ATA(ATA_STATUS);
    if (gayle) { if (!(GAYLE_CHANGE & 0x80)) return 0; GAYLE_CHANGE = 0x7c; }
    return asked && !(ATA_IRQ & 0x8000) && (status & 0x89) == expected;
}
static void ata_command(u32 sector, u8 command) {
    ATA(ATA_DEVICE) = 0xe0 | sector >> 24; ATA(ATA_COUNT) = 1;
    ATA(ATA_LBA) = sector; ATA(ATA_LBA + 4) = sector >> 8; ATA(ATA_LBA + 8) = sector >> 16;
    ATA(ATA_COMMAND) = command;
}
static u16 ata_read(u32 sector, u8 command, u16 *to) {
    ata_command(sector, command);
    if (!ata_step(0x08)) return 0;
    for (u16 i = 0; i < 256; i++) to[i] = ATA_DATA;
    return 1;
}
// Writes only what it has just read, so the disk stays as it was.
static u16 test_hard_disk(void) {
    u16 *const first = (u16 *)WORK, *const again = (u16 *)(WORK + 0x200), ok = 0;
    ata_base = a4000 ? 0xdd2022 : gayle ? 0xda0000 : 0xe98000;
    // An empty port of Gayle's or an A4000's has no register that remembers.
    if (gayle || a4000) { ATA(ATA_LBA) = 0x5a; controller = ATA(ATA_LBA) == 0x5a; }
    if (!controller) { add("none"); return ABSENT; }
    irq_off();
    ATA(ATA_CONTROL) = 0; if (!a4000) ATA_ENABLE = 0x8000;
    if (ata_read(0, 0xec, first)) {                 // IDENTIFY DEVICE, in the PC's byte order
        const u16 low = first[60] << 8 | first[60] >> 8, high = first[61] << 8 | first[61] >> 8;
        const u32 sectors = (u32)high << 16 | low, last = sectors - 1;
        add_dec(sectors >> 11); add(" MB");
        ok = ata_read(last, 0x20, first);
        if (ok) {
            ata_command(last, 0x30);
            while ((ATA(ATA_CONTROL) & 0x88) != 0x08) {}
            for (u16 i = 0; i < 256; i++) ATA_DATA = first[i];
            ok = ata_step(0x00) && ata_read(last, 0x20, again) && same(first, again, 256);
        }
    }
    if (!a4000) ATA_ENABLE = 0;
    REG(INTREQ) = PORTS;
    irq_on();
    return ok;
}

static const struct { const char *name; u16 (*run)(void); } tests[] = {
    {"ROM", test_rom}, {"Chip RAM", test_chip_ram}, {"Slow RAM", test_slow_ram}, {"68000", test_processor},
    {"Beam", test_frame}, {"Interrupts", test_interrupts}, {"CIA timers", test_timers}, {"CIA events", test_events},
    {"Copper", test_copper}, {"Blitter areas", test_blits}, {"Blitter lines", test_lines},
    {"Blitter speed", test_blit_speed}, {"Collisions", test_display}, {"Audio DMA", test_audio},
    {"Serial port", test_serial}, {"Floppy drive", test_drive},
    {"Fast RAM", test_fast_ram}, {"Hard disk", test_hard_disk}, {"ECS", test_ecs}};
enum { TESTS = sizeof tests / sizeof tests[0] };

// After the tests. ---------------------------------------------------------------------------------------------
static const u16 notes[4] = {424, 336, 283, 212};   // C, E, G, C

static void play(u16 channel) {
    tone(channel, WAVE, 8, notes[channel], volume[channel] = 48);
    REG(DMACON) = SET | 1 << channel;
}
static void sound(void) {                           // once a frame
    if (tune) { if (!(tune & 7)) play(4 - (tune >> 3)); tune--; }
    for (u16 i = 0; i < 4; i++)
        if (volume[i]) {
            REG(AUDIO + 16 * i + 8) = --volume[i];
            if (!volume[i]) REG(DMACON) = 1 << i;
        }
}

static void show_buttons(u16 x, u16 up, u16 down, u16 left, u16 right, u16 first, u16 second) {
    begin();
    add(up ? "U" : "-"); add(down ? "D" : "-"); add(left ? "L" : "-"); add(right ? "R" : "-");
    add(first ? " 1" : " -"); add(second ? "2" : "-");
    show(x, 13, WHITE, line);
}

static void live(void) {
    u16 x = 0, y = 0, mouse = REG(JOY0DAT), shown = 0;
    show(1, 13, WHITE, "Mouse           Port 1           Port 2           Keyboard");
    show(1, 14, WHITE, "F1 to F4 play a tone. Space runs the tests again.");
    REG(POTGO) = 0xff00;                            // second buttons: pulled up
    for (;;) {
        wait_frame();
        const u16 m = REG(JOY0DAT), j = REG(JOY1DAT), pots = REG(POTGOR), pra = CIAA(PRA);
        x += (s8)((m & 255) - (mouse & 255)); y += (s8)((m >> 8) - (mouse >> 8)); mouse = m;
        begin(); add_dec(x & 1023); add(","); add_dec(y & 1023); add("    ");
        show(7, 13, WHITE, line);
        show_buttons(24, (m >> 8 ^ m >> 9) & 1, (m ^ m >> 1) & 1, m >> 9 & 1, m >> 1 & 1, !(pra & 0x40), !(pots & 0x400));
        show_buttons(41, (j >> 8 ^ j >> 9) & 1, (j ^ j >> 1) & 1, j >> 9 & 1, j >> 1 & 1, !(pra & 0x80), !(pots & 0x4000));
        if (keys != shown) {
            shown = keys;
            begin();
            if (key == 0xfd || key == 0xfe) add("ready"); else { add_hex(key & 0x7f, 2); add(key & 0x80 ? " up  " : " down"); }
            show(60, 13, WHITE, line);
            if (key >= 0x50 && key < 0x54) play(key - 0x50);
            if (key == 0x40) return;
        }
    }
}

int main(void) {
    irq_off();
    REG(VPOSW) = 0x8000;                            // long frames
    ntsc = REG(VPOSR) >> 12 & 1;
    ecs = REG(VPOSR) >> 13 & 1;
    aga = (REG(VPOSR) >> 8 & 0x6e) == 0x22;
    REG(SERPER) = 30;                               // 115200 baud
    CIAB(DDRA) = 0xc0; CIAB(PRB) = 0xff; CIAB(DDRB) = 0xff;
    CIAA(ICR) = 0x7f; CIAB(ICR) = 0x7f; (void)CIAA(ICR); (void)CIAB(ICR);
    CIAB(TALO) = CIAB(TAHI) = CIAB(TBLO) = CIAB(TBHI) = 0xff;
    CIAB(CRB) = 0x51; CIAB(CRA) = 0x11;             // the clock behind now()
    REG(DMACON) = SET | MASTER | BLITTER;
    check_chip_ram();
    for (u32 *p = (u32 *)TEXT; p < (u32 *)0x20000; p++) *p = 0;
    for (u16 i = 0; i < 16; i++) ((s8 *)WAVE)[i] = i < 8 ? 30 * i - 105 : 345 - 30 * i;
    build_display();
    PTR(COP1LC) = LIST; REG(COPJMP1) = 0;
    REG(DMACON) = SET | MASTER | BITPLANES | COPPER | BLITTER | SPRITES | DISK;
    CIAA(ICR) = 0x88;                               // the keyboard
    REG(INTREQ) = 0x7fff; REG(INTENA) = 0xc000 | VERTB | PORTS | EXTER;
    irq_on();
    measure_lags();
    a4000 = aga && GARY(RAMSEY_VERSION) == 0x0f;
    if (!a4000) find_gayle();
    akiko = aga && AKIKO_ID == 0xcafe;
    if (gayle || akiko || a4000) draw_letters();
    if (aga) find_card();
    if (fes_cpu) measure_lags();                    // again: now its second-level cache has the code
    configure_boards();

    show(1, 0, WHITE, akiko ? "Amiga CD32 with a 68EC020 and the AGA chip set" :
                            fes_cpu ? "Amiga 4000 with the fast 680x0 and its FPU, and the AGA chip set" :
                            a4000 ? "Amiga 4000 with a 68030, an FPU and the AGA chip set" :
                            fpu_found ? "Amiga 1200 with a 68030 and FPU card and the AGA chip set" :
                            card ? "Amiga 1200 with a 68030 card and the AGA chip set" :
                            aga ? "Amiga 1200 with a 68EC020 and the AGA chip set" :
                            gayle ? "Cycle-accurate Amiga 600 with a 68000 and the Enhanced Chip Set" :
                            ecs ? "Cycle-accurate Amiga 500 Plus with a 68000 and the Enhanced Chip Set" :
                            "Cycle-accurate Amiga 500 with a 68000 and the original chip set");
    begin(); add("\r\nFES Amiga diagnostic, "); add(ntsc ? "NTSC\r\n" : "PAL\r\n"); send(line);
    for (;;) {
        u16 failed = 0;
        for (u16 i = 0; i < TESTS; i++) {
            static const char *const words[3] = {"FAIL", "OK  ", "-   "};
            const u16 x = (i < 16 ? i < 8 : !(i & 1)) ? 1 : 41, y = i < 16 ? 2 + (i & 7) : 10 + (i - 16) / 2;
            const char *const name = a4000 && tests[i].run == test_slow_ram ? "Fat Gary" :
                                     aga && tests[i].run == test_processor ? fes_cpu ? "680x0" : card ? "68030" : "68EC020" : tests[i].name;
            show(x, y, WHITE, name); show(x + 34, y, WHITE, "... ");
            begin();
            const u16 result = tests[i].run();
            REPORT->result[i] = result;
            failed += result == FAILED;
            show(x + 14, y, WHITE, line);
            show(x + 34, y, result == PASSED ? GREEN : result == FAILED ? RED : WHITE, words[result]);
            send(words[result]); send(" "); send(tests[i].name); send(": "); send(line); send("\r\n");
        }
        begin();
        if (failed) { add_dec(failed); add(failed == 1 ? " test failed" : " tests failed"); } else add("Every test passed");
        show(1, 12, failed ? RED : GREEN, line);
        send(line); send("\r\n");
        REPORT->tests = TESTS; REPORT->failed = failed; REPORT->magic = 0x444f4e45;
        tune = 32;
        live();
        REPORT->magic = 0;
        for (u16 y = 2; y < 15; y++) show(1, y, WHITE, "                                                                              ");
    }
}
