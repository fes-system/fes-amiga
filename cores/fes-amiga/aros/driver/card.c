// SPDX-License-Identifier: GPL-3.0-or-later
// A Picasso96 driver for the AmigaNext's graphics board (rtl/gfx_board.sv): 1280 x 720 pixels of 32 bits. AROS loads
// such drivers with its P96 monitor. On AmigaOS Picasso96 itself would; that has not been tried.
//
// card.S calls these functions with the registers. The offsets are those of Picasso96's struct BoardInfo.
typedef unsigned char  u8;
typedef unsigned short u16;
typedef unsigned int   u32;
typedef short          s16;

struct regs { u32 d[8], a[7], next; };
typedef struct regs *R;
#define ARG16(n) ((s16)r->d[n])

#define AT(type, base, offset) (*(volatile type *)((base) + (offset)))
enum {  // BoardInfo
    RegisterBase = 0, MemoryBase = 4, MemorySize = 12, BoardName = 16, ResolutionsList = 158, BoardType = 170,
    PaletteChipType = 174, GraphicsControllerType = 178, BitsPerCannon = 184, Flags = 186, SoftSpriteFlags = 190,
    RGBFormats = 200, MaxHorValue = 202, MaxVerValue = 212, MaxHorResolution = 222, MaxVerResolution = 232,
    MaxMemorySize = 242, MaxChunkSize = 246, MemoryClock = 250, PixelClockCount = 254, SetSwitchF = 282,
    SetColorArray = 286, SetDAC = 290, SetGCF = 294, SetPanningF = 298, CalculateBytesPerRowF = 302,
    CalculateMemoryF = 306, GetCompatibleFormatsF = 310, SetDisplayF = 314, ResolvePixelClockF = 318,
    GetPixelClockF = 322, SetClock = 326, SetMemoryMode = 330, SetWriteMask = 334, SetClearMask = 338,
    SetReadPlane = 342, WaitVerticalSyncF = 346, WaitBlitterF = 354, FillRectF = 382, FillRectDefault = 386,
    BlitRectF = 398, BlitRectDefault = 402, BlitRectNoMaskCompleteF = 430, BlitRectNoMaskCompleteDefault = 434,
    ModeInfo = 558, Border = 572, CardData = 1482,
};
enum { AROS = CardData };                                  // a flag of ours
enum { CLUT = 1, TRUEALPHA = 4, MODES = 5, B8G8R8A8 = 9, BLITTER = 1 << 15 };
enum {  // the board's registers
    CONTROL = 0x04, START = 0x08, STRIDE = 0x0C, STATUS = 0x10, SOURCE = 0x20, TARGET = 0x24, SOURCE_STEP = 0x28,
    TARGET_STEP = 0x2C, SIZE = 0x30, COLOUR = 0x34, COMMAND = 0x38, FILL = 1, COPY = 2,
};
enum { MAKER = 0xFE50, PRODUCT = 82, MEMORY = 127 << 20, REGISTERS = 0x7FF0000, WIDTH = 1280, HEIGHT = 720,
       PIXEL_CLOCK = 74250000 };

struct node { struct node *next, *last; u8 type; signed char priority; char *name; } __attribute__((packed));
struct mode {                                              // ModeInfo
    struct node node; s16 open; s16 active; u16 width, height; u8 depth, flags;
    u16 hor_total, hor_blank, hor_sync, hor_sync_size; u8 skew[2];
    u16 ver_total, ver_blank, ver_sync, ver_sync_size; u8 clock[2]; u32 pixel_clock;
} __attribute__((packed));
struct resolution {                                        // LibResolution
    struct node node; char id[6], name[22]; u32 display; u16 width, height, flags; struct mode *modes[MODES]; u32 board;
} __attribute__((packed));

extern u32 open_library(const char *name), find_board(u32 expansion, u32 maker, u32 product);
extern void close_library(u32 library);
extern void r_nothing(void), r_switch(void), r_display(void), r_mode(void), r_panning(void), r_row(void), r_memory(void),
    r_formats(void), r_resolve(void), r_clock(void), r_vsync(void), r_wait(void), r_fill(void), r_blit(void), r_blit_all(void);

static struct resolution resolution;
static struct mode modes[2];
static struct node dropped;

static void wait(u32 registers) { while (AT(u32, registers, STATUS) & 1) {} }

void FindCard(R r) {
    const u32 board = r->a[0], expansion = open_library("expansion.library");
    r->d[0] = 0;
    if (!expansion) return;
    const u32 found = find_board(expansion, MAKER, PRODUCT);
    close_library(expansion);
    if (!found) return;
    const u32 memory = AT(u32, found, 32);                 // cd_BoardAddr
    if (AT(u32, memory, REGISTERS) != 0xFE500001) return;
    AT(u32, board, MemoryBase) = memory;
    AT(u32, board, RegisterBase) = memory + REGISTERS;
    AT(u32, board, MemorySize) = MEMORY;
    r->d[0] = -1;
}

void InitCard(R r) {
    const u32 board = r->a[0], aros = open_library("aros.library");
    if (aros) close_library(aros);
    AT(u32, board, AROS) = aros;
    AT(u32, board, BoardName) = (u32)"AmigaNext";
    AT(u32, board, BoardType) = AT(u32, board, PaletteChipType) = AT(u32, board, GraphicsControllerType) = 0;
    AT(u16, board, BitsPerCannon) = 8;
    AT(u32, board, Flags) |= BLITTER;
    AT(u16, board, RGBFormats) = AT(u16, board, SoftSpriteFlags) = 1 << B8G8R8A8;
    if (aros) AT(u16, board, RGBFormats) |= 1 << CLUT;     // only for now: see GetPixelClock
    for (int i = 0; i < MODES; i++) {
        AT(u16, board, MaxHorValue + 2 * i) = AT(u16, board, MaxVerValue + 2 * i) = 8191;
        AT(u16, board, MaxHorResolution + 2 * i) = WIDTH;
        AT(u16, board, MaxVerResolution + 2 * i) = HEIGHT;
        AT(u32, board, PixelClockCount + 4 * i) = 1;
    }
    AT(u32, board, MaxMemorySize) = AT(u32, board, MaxChunkSize) = MEMORY;
    AT(u32, board, MemoryClock) = 100000000;
    static const u16 quiet[] = {SetColorArray, SetDAC, SetClock, SetMemoryMode, SetWriteMask, SetClearMask, SetReadPlane};
    for (unsigned i = 0; i < sizeof quiet / sizeof *quiet; i++) AT(u32, board, quiet[i]) = (u32)r_nothing;
    AT(u32, board, SetSwitchF) = (u32)r_switch;
    AT(u32, board, SetDisplayF) = (u32)r_display;
    AT(u32, board, SetGCF) = (u32)r_mode;
    AT(u32, board, SetPanningF) = (u32)r_panning;
    AT(u32, board, CalculateBytesPerRowF) = (u32)r_row;
    AT(u32, board, CalculateMemoryF) = (u32)r_memory;
    AT(u32, board, GetCompatibleFormatsF) = (u32)r_formats;
    AT(u32, board, ResolvePixelClockF) = (u32)r_resolve;
    AT(u32, board, GetPixelClockF) = (u32)r_clock;
    AT(u32, board, WaitVerticalSyncF) = (u32)r_vsync;
    AT(u32, board, WaitBlitterF) = (u32)r_wait;
    AT(u32, board, FillRectF) = (u32)r_fill;
    AT(u32, board, BlitRectF) = (u32)r_blit;
    AT(u32, board, BlitRectNoMaskCompleteF) = (u32)r_blit_all;
    r->d[0] = -1;
}

void Nothing(R r) { (void)r; }
void SetDisplay(R r) { r->d[0] = -1; }

// Whose picture there is: the board's or the Amiga's. The answer is how it was.
void SetSwitch(R r) {
    const u32 registers = AT(u32, r->a[0], RegisterBase);
    static u8 now;
    const u8 before = now;
    now = (s16)r->d[0] != 0;
    AT(u32, registers, CONTROL) = now;
    r->d[0] = before;
}
void SetGC(R r) {
    AT(u32, r->a[0], ModeInfo) = r->a[1];
    AT(u16, r->a[0], Border) = r->d[0];
}
static u32 row(u32 width) { return ((width & 0xFFFF) * 4 + 63) & ~63; }
void CalculateBytesPerRow(R r) { r->d[0] = row(r->d[0]); }
void CalculateMemory(R r) { r->d[0] = r->a[1]; }
void GetCompatibleFormats(R r) { r->d[0] = 1 << B8G8R8A8; }
void SetPanning(R r) {
    const u32 registers = AT(u32, r->a[0], RegisterBase), stride = row(r->d[0]);
    AT(u32, registers, START) = r->a[1] - AT(u32, r->a[0], MemoryBase) + ARG16(2) * stride + ARG16(1) * 4;
    AT(u32, registers, STRIDE) = stride;
}

static void timing(struct mode *mode) {
    mode->pixel_clock = PIXEL_CLOCK;
    mode->hor_total = 1650; mode->hor_blank = 0; mode->hor_sync = 110; mode->hor_sync_size = 40;
    mode->ver_total = 750; mode->ver_blank = 0; mode->ver_sync = 5; mode->ver_sync_size = 5;
}
void ResolvePixelClock(R r) { timing((struct mode *)r->a[1]); r->d[0] = 0; }

// AROS has a list of modes of its own, without 1280 x 720, and asks for the clock of each that the board allows, first
// of the 8-bit one and then of the 32-bit one. So with the first resolution's last question the board's own mode goes into
// AROS's list. That first one lands beside the list, no other is allowed any more, and the board is one without 8-bit
// modes, as it should be.
static void own_mode(u32 board) {
    struct node *list = (struct node *)(board + ResolutionsList);          // head, tail, and the last node's address
    struct node **last = (struct node **)&list->type;
    for (int i = 0; i < 2; i++) {
        struct mode *mode = &modes[i];
        timing(mode);
        mode->open = 1; mode->active = -1; mode->width = WIDTH; mode->height = HEIGHT; mode->depth = i ? 32 : 8;
    }
    resolution.modes[CLUT] = &modes[0]; resolution.modes[TRUEALPHA] = &modes[1];
    resolution.width = WIDTH; resolution.height = HEIGHT;
    resolution.display = 0x50081000; resolution.board = board;
    struct node *node = &resolution.node, *before = *last;
    node->next = (struct node *)(board + ResolutionsList + 4); node->last = before;
    before->next = node;
    *last = &dropped;
    for (int i = 0; i < MODES; i++) AT(u16, board, MaxHorValue + 2 * i) = 0;
    AT(u16, board, RGBFormats) = 1 << B8G8R8A8;
}
void GetPixelClock(R r) {
    const u32 board = r->a[0];
    const struct mode *mode = (const struct mode *)r->a[1];
    if (AT(u32, board, AROS) && mode->depth == 32 && !resolution.width) own_mode(board);
    r->d[0] = PIXEL_CLOCK;
}

void WaitVerticalSync(R r) {
    const u32 registers = AT(u32, r->a[0], RegisterBase);
    while (AT(u32, registers, STATUS) & 2) {}
    while (!(AT(u32, registers, STATUS) & 2)) {}
}
void WaitBlitter(R r) { wait(AT(u32, r->a[0], RegisterBase)); }

// The board would take a command and stop the processor until the last one is done. Waiting here lets interrupts in.
// RenderInfo: the address, and the bytes from line to line.
static u32 place(u32 board, u32 render, int x, int y) {
    return AT(u32, render, 0) - AT(u32, board, MemoryBase) + y * AT(s16, render, 4) + x * 4;
}
void FillRect(R r) {
    const u32 board = r->a[0], registers = AT(u32, board, RegisterBase);
    if (r->d[7] != B8G8R8A8 || (u8)r->d[5] != 0xFF) { r->next = AT(u32, board, FillRectDefault); return; }
    if (ARG16(2) <= 0 || ARG16(3) <= 0) return;
    wait(registers);
    AT(u32, registers, TARGET) = place(board, r->a[1], ARG16(0), ARG16(1));
    AT(u32, registers, TARGET_STEP) = AT(s16, r->a[1], 4);
    AT(u32, registers, SIZE) = r->d[3] << 16 | (r->d[2] & 0xFFFF);
    AT(u32, registers, COLOUR) = r->d[4];
    AT(u32, registers, COMMAND) = FILL;
}
static void copy(R r, u32 from, u32 to) {
    const u32 board = r->a[0], registers = AT(u32, board, RegisterBase);
    if (ARG16(4) <= 0 || ARG16(5) <= 0) return;
    wait(registers);
    AT(u32, registers, SOURCE) = place(board, from, ARG16(0), ARG16(1));
    AT(u32, registers, SOURCE_STEP) = AT(s16, from, 4);
    AT(u32, registers, TARGET) = place(board, to, ARG16(2), ARG16(3));
    AT(u32, registers, TARGET_STEP) = AT(s16, to, 4);
    AT(u32, registers, SIZE) = r->d[5] << 16 | (r->d[4] & 0xFFFF);
    AT(u32, registers, COMMAND) = COPY;
}
void BlitRect(R r) {
    if (r->d[7] != B8G8R8A8 || (u8)r->d[6] != 0xFF) r->next = AT(u32, r->a[0], BlitRectDefault);
    else copy(r, r->a[1], r->a[1]);
}
void BlitRectNoMaskComplete(R r) {
    if (r->d[7] != B8G8R8A8 || (u8)r->d[6] != 0x0C) r->next = AT(u32, r->a[0], BlitRectNoMaskCompleteDefault);
    else copy(r, r->a[1], r->a[2]);
}
