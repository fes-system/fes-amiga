// SPDX-License-Identifier: GPL-3.0-or-later
// An AHI driver for the sound part of the AmigaNext's board (rtl/board_sound.sv): stereo, 16 bits, 48 kHz. AHI mixes, and
// this puts what it mixed into the board's queue. audio.S calls these functions; the offsets are those of AHI's struct
// AHIAudioCtrlDrv, version 6.
typedef unsigned char  u8;
typedef unsigned short u16;
typedef unsigned int   u32;

#define AT(type, base, offset) (*(volatile type *)((base) + (offset)))
enum {  // AHIAudioCtrlDrv
    PlayerFunc = 12, MixFreq = 28, MixerFunc = 40, BuffSamples = 52, BuffSize = 64, BuffType = 68, PreTimerFunc = 84,
    PostTimerFunc = 88,
};
enum { ERROR = 1, MIXING = 2, TIMING = 4, KNOWSTEREO = 8, KNOWHIFI = 16 };     // what AllocAudio answers
enum { OK = 0, NOMEM = 1, UNKNOWN = 5, PLAY = 1, RECORD = 2, S16S = 3, S32S = 10 };
enum {  // tags that GetAttr is asked for
    Bits = 0x8000006E, Record = 0x80000072, Frequencies = 0x80000073, Frequency = 0x80000075, Author = 0x80000076,
    Copyright = 0x80000077, Version = 0x80000078, Index = 0x8000007C, Realtime = 0x8000007D, Outputs = 0x8000008B,
    Output = 0x8000008D,
};
enum { CONTROL = 4, LIMIT = 8, STATUS = 12, PAIR = 16, RUN = 1, INTERRUPT = 2, EMPTY = 4 };        // the board's registers
enum { MAKER = 0xFE50, PRODUCT = 82, REGISTERS = 0x7FE0000, IDENTITY = 0xFE500101, RATE = 48000, EXTER = 13 };
// The processor can't do anything for up to 10 ms if it touches the picture while the blitter works. So the next
// pairs are due when 21 ms are left.
enum { QUEUE = 2048, LOW = 1024 };

extern u32 open_library(const char *name), find_board(u32 expansion, u32 maker, u32 product), allocate_memory(u32 size);
extern void close_library(u32 library), free_memory(u32 memory), interrupt(void), fill(void);
extern void add_server(u32 number, void *interrupt), remove_server(u32 number, void *interrupt);
extern u32 call_hook(u32 hook, u32 object, u32 message);
extern const char ident[];

struct interrupt { u32 next, last; u8 type; signed char priority; const char *name; u32 data; void (*code)(void); } __attribute__((packed));
struct interrupt server = {0, 0, 2, 0, "amiganext.audio", 0, interrupt}, soft = {0, 0, 2, 0, "amiganext.audio", 0, fill};
static u32 registers, user, buffer, left;                  // left: pairs of the buffer that are not in the queue yet
static const volatile u16 *at;

u32 FindSound(void) {
    if (registers) return registers;
    const u32 expansion = open_library("expansion.library");
    if (!expansion) return 0;
    const u32 found = find_board(expansion, MAKER, PRODUCT);
    close_library(expansion);
    if (!found) return 0;
    const u32 here = AT(u32, found, 32) + REGISTERS;       // cd_BoardAddr
    if (AT(u32, here, 0) != IDENTITY) return 0;            // an older board
    return registers = server.data = here;
}

u32 AllocAudio(u32 control) {
    if (user) return ERROR;
    user = control;
    AT(u32, control, MixFreq) = RATE;
    return KNOWHIFI | KNOWSTEREO | MIXING | TIMING;
}

void Stop(u32 what) {
    if (!(what & PLAY) || !buffer) return;
    AT(u32, registers, CONTROL) = EMPTY;                   // after this no interrupt is on its way any more
    remove_server(EXTER, &server);
    free_memory(buffer);
    buffer = 0;
}
// AHI calls this even if AllocAudio failed for somebody else.
void FreeAudio(u32 control) {
    if (user != control) return;
    Stop(PLAY);
    user = 0;
}

u32 Start(u32 what, u32 control) {
    Stop(what);
    if (what & RECORD) return UNKNOWN;
    if (!(what & PLAY)) return OK;
    buffer = allocate_memory(AT(u32, control, BuffSize));
    if (!buffer) return NOMEM;
    left = 0;
    add_server(EXTER, &server);
    AT(u32, registers, LIMIT) = LOW;
    AT(u32, registers, CONTROL) = EMPTY | RUN | INTERRUPT;
    return OK;
}

// The software interrupt: fills the queue to more than LOW.
void Fill(void) {
    if (!buffer) return;
    const int wide = AT(u32, user, BuffType) == S32S;
    for (;;) {
        u32 room = QUEUE - (AT(u32, registers, STATUS) & 0xFFF);
        if (!left) {
            if (room < QUEUE - LOW) break;
            const u16 skip = call_hook(AT(u32, user, PreTimerFunc), user, 0);              // the processor is too busy
            call_hook(AT(u32, user, PlayerFunc), user, 0);
            if (!skip) call_hook(AT(u32, user, MixerFunc), user, buffer);
            call_hook(AT(u32, user, PostTimerFunc), user, 0);
            left = AT(u32, user, BuffSamples);
            at = (const volatile u16 *)buffer;
            if (skip) for (u32 i = 0, n = left * (wide ? 2 : 1); i < n; i++) ((volatile u32 *)buffer)[i] = 0;
        }
        u32 n = left < room ? left : room;
        left -= n;
        if (wide) for (; n; n--, at += 4) AT(u32, registers, PAIR) = at[0] << 16 | at[2];
        else for (; n; n--, at += 2) AT(u32, registers, PAIR) = *(const volatile u32 *)at;
        if (left) break;                                   // the queue is full
    }
    AT(u32, registers, CONTROL) = RUN | INTERRUPT;
}

u32 GetAttr(u32 attribute, u32 argument, u32 other) {
    (void)argument;
    switch (attribute) {
        case Bits: return 16;
        case Frequencies: return 1;
        case Frequency: return RATE;
        case Index: case Record: return 0;
        case Realtime: case Outputs: return 1;
        case Author: return (u32)"FES";
        case Copyright: return (u32)"GPL-3.0-or-later";
        case Version: return (u32)ident;
        case Output: return (u32)"HDMI";
        default: return other;
    }
}
