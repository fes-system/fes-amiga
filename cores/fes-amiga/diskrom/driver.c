// SPDX-License-Identifier: GPL-3.0-or-later
// fesdisk.device: the driver in the disk controller's ROM, for Kickstart 1.3
// and later. (1.2 doesn't start boards from their ROM.)
//
// It mounts the partitions that the disk's Rigid Disk Block describes, loads the
// file systems that are stored there if Kickstart's are older or missing, and
// offers the partitions for booting. A disk without a Rigid Disk Block that
// starts with "DOS" is one partition, as emulators keep them in hardfiles.
//
// Requests wait in a port for the driver's task, which sleeps while the drive
// works. The driver has no variables of its own, only what it allocates.
//
// Written from the Amiga ROM Kernel Reference Manuals; structures have the names
// of their fields there.
typedef unsigned char  u8;
typedef unsigned short u16;
typedef unsigned long  u32;
typedef signed char    s8;
#define NULL ((void *)0)
#define TAG(a, b, c, d) ((u32)(a) << 24 | (u32)(b) << 16 | (c) << 8 | (d))
#define NONE 0xFFFFFFFFul                   // ends the lists on the disk

// Exec and expansion. ----------------------------------------------------------------
struct Node { struct Node *succ, *pred; u8 type; s8 pri; const char *name; } __attribute__((packed));
struct List { struct Node *head, *tail, *tail_pred; u8 type, pad; } __attribute__((packed));
struct MsgPort { struct Node node; u8 flags, sig_bit; void *sig_task; struct List list; } __attribute__((packed));
struct Library {
    struct Node node; u8 flags, pad; u16 neg_size, pos_size, version, revision; const char *id; u32 sum;
    u16 open_count;
} __attribute__((packed));
struct Interrupt { struct Node node; void *data; void (*code)(void); } __attribute__((packed));
struct Task {
    struct Node node; u8 flags, state; s8 idnest, tdnest; u32 sig_alloc, sig_wait, sig_recvd, sig_except;
    u16 trap_alloc, trap_able; void *except_data, *except_code, *trap_data, *trap_code, *sp_reg, *sp_lower, *sp_upper;
    void *switch_code, *launch_code; struct List mem_entry; void *user_data;
} __attribute__((packed));
struct Request {                            // struct IOStdReq
    struct Node node; struct MsgPort *reply_port; u16 msg_length; struct Library *device; struct MsgPort *unit;
    u16 command; u8 flags; s8 error; u32 actual, length; void *data; u32 offset;
} __attribute__((packed));
enum { NT_TASK = 1, NT_INTERRUPT = 2, NT_DEVICE = 3, NT_MSGPORT = 4, NT_MESSAGE = 5, NT_RESOURCE = 8, NT_BOOTNODE = 16 };
enum { MEMF_PUBLIC = 1, MEMF_CLEAR = 0x10000 };
enum { IOF_QUICK = 1 };

// Calls: the base in A6, the arguments where the call wants them. The compiler
// needs A6, so it changes places with A4. (Not with A5: with -mpcrel the compiler
// doesn't restore that one for its callers.)
#define CALL(base, offset, args...) ({ \
    register u32 d0_ __asm__("d0"); register void *base_ __asm__("a4") = (base); \
    __asm__ volatile("exg %%a4,%%a6\n\tjsr " #offset "(%%a6)\n\texg %%a4,%%a6" \
                     : "=r"(d0_), "+a"(base_) : args : "a0", "a1", "d1", "cc", "memory"); d0_; })
static u32 call_a1(void *base, int which, const void *a1, u32 d0) {
    register const void *a1_ __asm__("a1") = a1; register u32 d0_ __asm__("d0") = d0;
    register char *entry __asm__("a0") = (char *)base + which; register void *base_ __asm__("a4") = base;
    __asm__ volatile("exg %%a4,%%a6\n\tjsr (%%a0)\n\texg %%a4,%%a6"
                     : "+a"(a1_), "+d"(d0_), "+a"(entry), "+a"(base_) : : "d1", "cc", "memory");
    return d0_;
}
static u32 call_a0(void *base, int which, const void *a0, const void *a1, u32 d0, u32 d1) {
    register const void *a0_ __asm__("a0") = a0; register const void *a1_ __asm__("a1") = a1;
    register u32 d0_ __asm__("d0") = d0, d1_ __asm__("d1") = d1;
    register char *entry __asm__("a3") = (char *)base + which; register void *base_ __asm__("a4") = base;
    __asm__ volatile("exg %%a4,%%a6\n\tjsr (%%a3)\n\texg %%a4,%%a6"
                     : "+a"(a0_), "+a"(a1_), "+d"(d0_), "+d"(d1_), "+a"(base_) : "a"(entry) : "cc", "memory");
    return d0_;
}
#define AllocMem(size, kind)   ((void *)call_a0(exec, -198, NULL, NULL, size, kind))
#define FreeMem(at, size)      call_a1(exec, -210, at, size)
#define Forbid()               call_a1(exec, -132, NULL, 0)
#define Permit()               call_a1(exec, -138, NULL, 0)
#define AddIntServer(n, i)     call_a1(exec, -168, i, n)
#define Enqueue(list, node)    call_a0(exec, -270, list, node, 0, 0)
#define AddHead(list, node)    call_a0(exec, -240, list, node, 0, 0)
#define Wait(signals)          call_a1(exec, -318, NULL, signals)
#define PutMsg(port, msg)      call_a0(exec, -366, port, msg, 0, 0)
#define GetMsg(port)           ((void *)call_a0(exec, -372, port, NULL, 0, 0))
#define ReplyMsg(msg)          call_a1(exec, -378, msg, 0)
#define AddDevice(device)      call_a1(exec, -432, device, 0)
#define AddResource(resource)  call_a1(exec, -486, resource, 0)
#define OpenResource(name)     ((void *)call_a1(exec, -498, name, 0))
#define OpenLibrary(name, v)   ((void *)call_a1(exec, -552, name, v))
#define CloseLibrary(library)  call_a1(exec, -414, library, 0)
#define CacheClearU()          call_a1(exec, -636, NULL, 0)      // V37
#define MakeDosNode(packet)    ((struct DeviceNode *)call_a0(expansion, -144, packet, NULL, 0, 0))
#define AddBootNode(pri, flags, node, dev) call_a0(expansion, -36, node, dev, pri, flags)      // V36

static void AddTask(void *exec, struct Task *task, void *entry) {
    register struct Task *a1_ __asm__("a1") = task; register void *a2_ __asm__("a2") = entry;
    register void *a3_ __asm__("a3") = NULL; register void *base_ __asm__("a4") = exec;
    __asm__ volatile("exg %%a4,%%a6\n\tjsr -282(%%a6)\n\texg %%a4,%%a6"
                     : "+a"(a1_), "+a"(base_) : "a"(a2_), "a"(a3_) : "d0", "d1", "a0", "cc", "memory");
}

struct DeviceNode {
    u32 next, type, task, lock, handler, stack_size, priority, startup, seg_list, global_vec, name;
} __attribute__((packed));
struct BootNode { struct Node node; u16 flags; struct DeviceNode *device; } __attribute__((packed));
struct FileSysEntry { struct Node node; u32 dos_type, version, patch_flags, patch[9]; } __attribute__((packed));
struct FileSysResource { struct Node node; const char *creator; struct List entries; } __attribute__((packed));
enum { SEG_LIST = 7, GLOBAL_VEC = 8 };      // of patch[], which DeviceNode's fields from type on follow
enum { MOUNT_LIST = 74 };                   // in ExpansionBase

// The device. ------------------------------------------------------------------------
struct Disk {
    struct Library library;
    void *exec;
    struct MsgPort port;                    // the only unit
    struct Task task;
    struct Interrupt server;
    struct { volatile u8 *ata; void *task; u32 signals; volatile u8 status; u8 pad; } irq;   // irq_entry knows it
    u8 running;                             // the task is there and the drive may interrupt
    u8 multiple;
    u32 sectors, cylinders, heads, spt;
    u32 stack[512];
};
enum { SIG_REQUEST = 1ul << 16, SIG_DRIVE = 1ul << 17 };

// ATA registers, as offsets from the board's 8000. The upper byte is the register.
enum { DATA = 0x00, FEATURES = 0x04, ERROR = 0x04, COUNT = 0x08, NUMBER = 0x0C, LOW = 0x10, HIGH = 0x14, DEVICE = 0x18,
       STATUS = 0x1C, COMMAND = 0x1C, CONTROL = 0x1018, IRQ = 0x4000 };
enum { ERR = 0x01, DRQ = 0x08, BSY = 0x80 };
enum { IOERR_OPENFAIL = -1, IOERR_NOCMD = -3, IOERR_BADLENGTH = -4, IOERR_BADADDRESS = -5,
       TDERR_NotSpecified = 20, HFERR_BadStatus = 45 };

extern void open_entry(void), close_entry(void), null_entry(void), begin_entry(void), abort_entry(void),
    task_entry(void), irq_entry(void);
extern void read_words(volatile u8 *port, void *to, u32 sectors), write_words(volatile u8 *port, const void *from, u32 sectors);

// Returns the status once the drive is done with a step. Before the task runs
// there is nobody to wake, so the drive is watched.
static u8 finished(struct Disk *d) {
    void *exec = d->exec;
    volatile u8 *ata = d->irq.ata;
    if (d->running) {
        while (!(Wait(SIG_DRIVE) & SIG_DRIVE));
        return d->irq.status;
    }
    while (ata[CONTROL] & BSY);
    return ata[STATUS];
}

static u8 simple_command(struct Disk *d, u8 count, u8 command) {
    d->irq.ata[DEVICE] = 0xE0;
    d->irq.ata[COUNT] = count;
    d->irq.ata[COMMAND] = command;
    return finished(d) & ERR;
}

static u8 transfer(struct Disk *d, int write, u32 lba, u32 sectors, u8 *at) {
    volatile u8 *ata = d->irq.ata;
    if (lba >= d->sectors || sectors > d->sectors - lba) return IOERR_BADLENGTH;
    while (sectors) {
        u32 left = sectors < 256 ? sectors : 256;
        sectors -= left;
        ata[COUNT] = left;
        ata[NUMBER] = lba; ata[LOW] = lba >> 8; ata[HIGH] = lba >> 16;
        ata[DEVICE] = 0xE0 | lba >> 24;
        lba += left;
        ata[COMMAND] = write ? 0xC5 : 0xC4;
        if (write) while (ata[CONTROL] & BSY);          // no interrupt before the first block
        while (left) {
            const u32 now = left < d->multiple ? left : d->multiple;
            if (!write && finished(d) & ERR) return TDERR_NotSpecified;
            if (!(ata[CONTROL] & DRQ)) return TDERR_NotSpecified;
            if (write) {
                write_words(ata, at, now);
                if (finished(d) & ERR) return TDERR_NotSpecified;
            } else read_words(ata, at, now);
            at += now << 9;
            left -= now;
        }
    }
    return 0;
}

static void clear(void *at, u32 bytes) { u8 *p = at; while (bytes--) *p++ = 0; }
static void copy(void *to, const void *from, u32 bytes) { u8 *p = to; const u8 *q = from; while (bytes--) *p++ = *q++; }
void *memcpy(void *to, const void *from, u32 bytes) { copy(to, from, bytes); return to; }     // the compiler's

// Requests. ----------------------------------------------------------------------------
enum { CMD_READ = 2, CMD_WRITE = 3, CMD_UPDATE = 4, CMD_CLEAR = 5, CMD_STOP = 6, CMD_START = 7, CMD_FLUSH = 8, TD_MOTOR = 9,
       TD_SEEK = 10, TD_FORMAT = 11, TD_REMOVE = 12, TD_CHANGENUM = 13, TD_CHANGESTATE = 14, TD_PROTSTATUS = 15,
       TD_GETDRIVETYPE = 18, TD_GETNUMTRACKS = 19, TD_ADDCHANGEINT = 20, TD_REMCHANGEINT = 21, TD_GETGEOMETRY = 22,
       TD_READ64 = 24, TD_WRITE64 = 25, TD_SEEK64 = 26, TD_FORMAT64 = 27, HD_SCSICMD = 28,
       NSCMD_DEVICEQUERY = 0x4000, NSCMD_TD_READ64 = 0xC000, NSCMD_TD_WRITE64 = 0xC001, NSCMD_TD_SEEK64 = 0xC002,
       NSCMD_TD_FORMAT64 = 0xC003 };
static const u16 commands[] = { CMD_READ, CMD_WRITE, CMD_UPDATE, CMD_CLEAR, CMD_STOP, CMD_START, CMD_FLUSH, TD_MOTOR,
    TD_SEEK, TD_FORMAT, TD_CHANGENUM, TD_CHANGESTATE, TD_PROTSTATUS, TD_GETDRIVETYPE, TD_GETNUMTRACKS, TD_ADDCHANGEINT,
    TD_REMCHANGEINT, TD_GETGEOMETRY, TD_READ64, TD_WRITE64, TD_SEEK64, TD_FORMAT64, HD_SCSICMD, NSCMD_DEVICEQUERY,
    NSCMD_TD_READ64, NSCMD_TD_WRITE64, NSCMD_TD_SEEK64, NSCMD_TD_FORMAT64, 0 };

static void answer(struct Request *io, const void *from, u32 bytes) {
    if (io->length < bytes) bytes = io->length;
    copy(io->data, from, bytes);
    io->actual = bytes;
}

static void sectors_of(struct Disk *d, struct Request *io, int write, u32 high) {
    const u32 bytes = io->length, offset = io->offset;
    if ((offset | bytes) & 511 || high >> 9) { io->error = IOERR_BADLENGTH; return; }
    if ((u32)io->data & 1) { io->error = IOERR_BADADDRESS; return; }
    if (!bytes) return;
    if (!(io->error = transfer(d, write, high << 23 | offset >> 9, bytes >> 9, io->data))) io->actual = bytes;
}

// The few SCSI commands that partitioning tools use to look at a disk.
struct ScsiCmd {
    u8 *data; u32 length, actual; u8 *command; u16 cmd_length, cmd_actual; u8 flags, status;
    u8 *sense; u16 sense_length, sense_actual;
} __attribute__((packed));
static void put(u8 *at, u32 value) { at[0] = value >> 24; at[1] = value >> 16; at[2] = value >> 8; at[3] = value; }
static void scsi(struct Disk *d, struct Request *io) {
    struct ScsiCmd *s = io->data;
    const u8 *c = s->command;
    u8 reply[64], n = 0;
    u32 lba = 0, count = 0;
    s->cmd_actual = s->cmd_length; s->actual = 0; s->sense_actual = 0; s->status = 0;
    clear(reply, sizeof reply);
    switch (c[0]) {
    case 0x00: case 0x1B: case 0x35: break;                             // ready, start, flush
    case 0x03: reply[0] = 0x70; reply[7] = 10; n = 18; break;           // REQUEST SENSE: nothing to say
    case 0x12:                                                          // INQUIRY
        reply[2] = 2; reply[3] = 2; reply[4] = 31;
        copy(reply + 8, "FES     Amiga hard disk 1.0 ", 28);
        n = 36; break;
    case 0x25: put(reply, d->sectors - 1); put(reply + 4, 512); n = 8; break;   // READ CAPACITY
    case 0x1A: {                                                        // MODE SENSE: geometry
        const u8 page = c[2] & 0x3F;
        u8 *p = reply + 12;
        if (page != 3 && page != 4 && page != 0x3F) goto refuse;
        reply[3] = 8; put(reply + 4, d->sectors); put(reply + 8, 512);
        if (page != 4) { p[0] = 3; p[1] = 22; p[11] = d->spt; p[12] = 2; p += 24; }
        if (page != 3) { p[0] = 4; p[1] = 22; p[2] = d->cylinders >> 16; p[3] = d->cylinders >> 8; p[4] = d->cylinders;
                         p[5] = d->heads; p += 24; }
        n = p - reply; reply[0] = n - 1;
        break; }
    case 0x08: case 0x0A:
        lba = (u32)(c[1] & 0x1F) << 16 | (u32)c[2] << 8 | c[3]; count = c[4] ? c[4] : 256; goto data;
    case 0x28: case 0x2A:
        lba = (u32)c[2] << 24 | (u32)c[3] << 16 | (u32)c[4] << 8 | c[5]; count = (u32)c[7] << 8 | c[8];
    data:
        if (!count) return;
        if (count << 9 > s->length || (u32)s->data & 1) { io->error = IOERR_BADLENGTH; return; }
        if (transfer(d, c[0] & 2, lba, count, s->data)) goto refuse;
        s->actual = count << 9;
        return;
    default:
    refuse:
        s->status = 2; io->error = HFERR_BadStatus;                     // ILLEGAL REQUEST
        if (s->flags & 6 && s->sense && s->sense_length >= 18) {
            clear(s->sense, 18); s->sense[0] = 0x70; s->sense[2] = 5; s->sense[7] = 10; s->sense[12] = 0x20;
            s->sense_actual = 18;
        }
        return;
    }
    if (n > s->length) n = s->length;
    copy(s->data, reply, n);
    s->actual = n;
}

void device_task(struct Disk *d) {
    void *exec = d->exec;
    for (;;) {
        struct Request *io = GetMsg(&d->port);
        if (!io) { Wait(SIG_REQUEST); continue; }
        switch (io->command) {
        case CMD_READ: sectors_of(d, io, 0, 0); break;
        case CMD_WRITE: case TD_FORMAT: sectors_of(d, io, 1, 0); break;
        case TD_READ64: case NSCMD_TD_READ64: { const u32 high = io->actual; io->actual = 0; sectors_of(d, io, 0, high); break; }
        case HD_SCSICMD: scsi(d, io); break;
        default: { const u32 high = io->actual; io->actual = 0; sectors_of(d, io, 1, high); break; }
        }
        ReplyMsg(io);
    }
}

void device_begin(struct Disk *d, struct Request *io) {
    void *exec = d->exec;
    io->node.type = NT_MESSAGE;
    io->error = 0;
    switch (io->command) {
    case CMD_READ: case CMD_WRITE: case TD_FORMAT: case HD_SCSICMD:
        io->actual = 0;                     // and on to the task
    case TD_READ64: case TD_WRITE64: case TD_FORMAT64:
    case NSCMD_TD_READ64: case NSCMD_TD_WRITE64: case NSCMD_TD_FORMAT64:
        io->flags &= ~IOF_QUICK;
        PutMsg(&d->port, io);
        return;
    case TD_ADDCHANGEINT:                   // stays out until it is taken back; the disk never changes
        io->flags &= ~IOF_QUICK;
        return;
    case CMD_UPDATE: case CMD_CLEAR: case CMD_STOP: case CMD_START: case CMD_FLUSH: case TD_MOTOR: case TD_SEEK:
    case TD_SEEK64: case NSCMD_TD_SEEK64: case TD_REMCHANGEINT: case TD_CHANGESTATE: case TD_PROTSTATUS:
        io->actual = 0; break;
    case TD_CHANGENUM: case TD_GETDRIVETYPE:
        io->actual = 1; break;
    case TD_GETNUMTRACKS: io->actual = d->cylinders * d->heads; break;
    case TD_GETGEOMETRY: {
        const u32 g[8] = { 512, d->sectors, d->cylinders, d->heads * d->spt, d->heads, d->spt, MEMF_PUBLIC, 0 };
        answer(io, g, sizeof g);
        break; }
    case NSCMD_DEVICEQUERY: {
        u32 q[4];                           // format, size, type (trackdisk) and subtype, commands
        q[0] = 0; q[1] = 16; q[2] = 5ul << 16; q[3] = (u32)commands;
        if (io->length < 16) io->error = IOERR_BADLENGTH; else answer(io, q, 16);
        break; }
    default: io->error = IOERR_NOCMD;
    }
    if (!(io->flags & IOF_QUICK)) ReplyMsg(io);
}

u32 device_open(struct Disk *d, struct Request *io, u32 unit) {
    io->node.type = NT_MESSAGE;
    if (unit) { io->error = IOERR_OPENFAIL; io->device = NULL; return IOERR_OPENFAIL; }
    d->library.open_count++;
    io->error = 0;
    io->unit = &d->port;
    return 0;
}
void device_close(struct Disk *d) { d->library.open_count--; }

// File systems from the disk. --------------------------------------------------------------
static int block(struct Disk *d, u32 lba, u32 id, u32 *to) {
    u32 sum = 0;
    if (transfer(d, 0, lba, 1, (u8 *)to) || to[0] != id || to[1] < 5 || to[1] > 128) return 0;
    for (u32 i = 0; i < to[1]; i++) sum += to[i];
    return !sum;
}

// A program in AmigaDOS's load format, spread over LSEG blocks.
struct Load { struct Disk *d; u32 next, at, left; u32 buffer[128]; u8 bad; };
static u32 word(struct Load *l) {
    if (!l->left) {
        if (l->bad || l->next == NONE || !block(l->d, l->next, TAG('L', 'S', 'E', 'G'), l->buffer)) { l->bad = 1; return 0; }
        l->next = l->buffer[4]; l->at = 5; l->left = l->buffer[1] - 5;
        if (!l->left) { l->bad = 1; return 0; }
    }
    l->left--;
    return l->buffer[l->at++];
}
enum { HUNK_CODE = 0x3E9, HUNK_DATA, HUNK_BSS, HUNK_RELOC32, HUNK_SYMBOL = 0x3F0, HUNK_DEBUG, HUNK_END, HUNK_HEADER,
       HUNK_DREL32 = 0x3F7, HUNK_RELOC32SHORT = 0x3FC, MAX_HUNKS = 32 };
struct Hunk { u32 size, next; u32 data[]; };          // size of the allocation; next as AmigaDOS keeps it

static u32 load_file_system(struct Disk *d, struct Load *l, u32 first) {
    void *exec = d->exec;
    struct Hunk *hunk[MAX_HUNKS];
    u32 hunks, current = 0;
    l->d = d; l->next = first; l->left = 0; l->bad = 0;
    if (word(l) != HUNK_HEADER || word(l) != 0) return 0;
    hunks = word(l);
    if (word(l) != 0 || word(l) != hunks - 1 || hunks - 1 >= MAX_HUNKS) return 0;
    for (u32 i = 0; i < hunks; i++) hunk[i] = NULL;
    for (u32 i = 0; i < hunks; i++) {
        const u32 size = word(l), bytes = ((size & 0x3FFFFFFF) << 2) + 8;
        u32 kind = MEMF_PUBLIC | MEMF_CLEAR | (size >> 30 & 1 ? 2 : 0) | (size >> 30 & 2 ? 4 : 0);
        if (size >> 30 == 3) kind = word(l) | MEMF_CLEAR;
        if (l->bad || bytes > 1ul << 20 || !(hunk[i] = AllocMem(bytes, kind))) goto fail;
        hunk[i]->size = bytes;
        if (i) hunk[i - 1]->next = (u32)&hunk[i]->next >> 2;
    }
    while (current < hunks) {
        const u32 room = (hunk[current]->size - 8) >> 2;
        u32 n, which, kind = word(l) & 0x3FFFFFFF;
        if (l->bad) goto fail;
        switch (kind) {
        case HUNK_CODE: case HUNK_DATA:
            if ((n = word(l) & 0x3FFFFFFF) > room) goto fail;
            for (u32 i = 0; i < n; i++) hunk[current]->data[i] = word(l);
            break;
        case HUNK_BSS: word(l); break;
        case HUNK_RELOC32:
            while ((n = word(l))) {
                if ((which = word(l)) >= hunks) goto fail;
                while (n--) {
                    const u32 at = word(l);
                    if (l->bad || at & 1 || at + 4 > room << 2) goto fail;
                    *(u32 *)((u8 *)hunk[current]->data + at) += (u32)hunk[which]->data;
                }
            }
            break;
        case HUNK_DREL32: case HUNK_RELOC32SHORT: {      // the same in 16-bit words, filled up to an even number
            u32 pair = 0, odd = 0;
#define SHORT() (odd ^= 1, odd ? (pair = word(l)) >> 16 : pair & 0xFFFF)
            while ((n = SHORT())) {
                if ((which = SHORT()) >= hunks) goto fail;
                while (n--) {
                    const u32 at = SHORT();
                    if (l->bad || at & 1 || at + 4 > room << 2) goto fail;
                    *(u32 *)((u8 *)hunk[current]->data + at) += (u32)hunk[which]->data;
                }
            }
            break; }
        case HUNK_SYMBOL: while (!l->bad && (n = word(l) & 0xFFFFFF)) for (n++; n--;) word(l); break;
        case HUNK_DEBUG: for (n = word(l); n-- && !l->bad;) word(l); break;
        case HUNK_END: current++; break;
        default: goto fail;
        }
    }
    return (u32)&hunk[0]->next >> 2;
fail:
    for (u32 i = 0; i < hunks; i++) if (hunk[i]) FreeMem(hunk[i], hunk[i]->size);
    return 0;
}

// Kickstart 2.0 has the list of file systems. Before that the first driver makes it.
static struct FileSysResource *file_systems(void *exec) {
    struct FileSysResource *r = OpenResource("FileSystem.resource");
    if (r || !(r = AllocMem(sizeof *r, MEMF_PUBLIC | MEMF_CLEAR))) return r;
    r->node.type = NT_RESOURCE; r->node.name = "FileSystem.resource";
    r->creator = "fesdisk.device";
    r->entries.head = (struct Node *)&r->entries.tail; r->entries.tail_pred = (struct Node *)&r->entries.head;
    AddResource(r);
    return r;
}

static struct FileSysEntry *best_file_system(struct FileSysResource *r, u32 dos_type) {
    struct FileSysEntry *best = NULL;
    for (struct Node *n = r->entries.head; n->succ; n = n->succ) {
        struct FileSysEntry *e = (struct FileSysEntry *)n;
        if (e->dos_type == dos_type && (!best || e->version > best->version)) best = e;
    }
    return best;
}

static void add_file_systems(struct Disk *d, struct FileSysResource *r, u32 at, u32 *b, struct Load *l) {
    void *exec = d->exec;
    for (int i = 0; at != NONE && i < 32 && block(d, at, TAG('F', 'S', 'H', 'D'), b); i++, at = b[4]) {
        const struct FileSysEntry *known = best_file_system(r, b[8]);
        struct FileSysEntry *e;
        u32 segments;
        if (known && known->version >= b[9]) continue;
        if (!(segments = load_file_system(d, l, b[18]))) continue;
        if (!(e = AllocMem(sizeof *e, MEMF_PUBLIC | MEMF_CLEAR))) return;
        e->node.name = "fesdisk.device";
        e->dos_type = b[8]; e->version = b[9]; e->patch_flags = b[10] | 1 << SEG_LIST;
        for (int k = 0; k < 9; k++) e->patch[k] = b[11 + k];
        e->patch[SEG_LIST] = segments;
        AddHead(&r->entries, e);
    }
}

// Partitions. ----------------------------------------------------------------------------------
struct Packet { const char *name, *exec_name; u32 unit, flags, env[20]; };
enum { E_TABLE, E_BLOCK, E_ORIGIN, E_SURFACES, E_PER_BLOCK, E_TRACK, E_RESERVED, E_PREALLOC, E_INTERLEAVE, E_LOW, E_HIGH,
       E_BUFFERS, E_MEMORY, E_MAX, E_MASK, E_PRIORITY, E_TYPE };

static void mount(struct Disk *d, struct Library *expansion, struct FileSysResource *r, struct Packet *p, int bootable,
                  void *config_dev) {
    void *exec = d->exec;
    const struct FileSysEntry *e = r ? best_file_system(r, p->env[E_TYPE]) : NULL;
    const s8 priority = bootable ? (s8)p->env[E_PRIORITY] : -128;
    struct DeviceNode *node;
    // Without an entry AmigaDOS takes the old file system, which would call others damaged.
    if (!e && p->env[E_TYPE] != TAG('D', 'O', 'S', 0)) return;
    if (!(node = MakeDosNode(p))) return;
    if (e)
        for (int k = 0; k < 9; k++)
            if (e->patch_flags >> k & 1) (&node->type)[k] = e->patch[k];
    if (expansion->version >= 36) AddBootNode(priority, 1, node, bootable ? config_dev : NULL);
    else {
        struct BootNode *b = AllocMem(sizeof *b, MEMF_PUBLIC | MEMF_CLEAR);
        if (!b) return;
        b->node.type = NT_BOOTNODE; b->node.pri = priority; b->node.name = config_dev;
        b->device = node;
        Forbid();
        Enqueue((u8 *)expansion + MOUNT_LIST, b);
        Permit();
    }
}

static void mount_all(struct Disk *d, void *config_dev) {
    void *exec = d->exec;
    struct Library *expansion = OpenLibrary("expansion.library", 0);
    struct { u32 b[128]; char name[32]; struct Packet p; struct Load l; } *w = AllocMem(sizeof *w, MEMF_PUBLIC | MEMF_CLEAR);
    if (expansion && w) {
        struct FileSysResource *r = file_systems(exec);
        u32 at;
        w->p.name = w->name; w->p.exec_name = d->library.node.name;
        for (at = 0; at < 16 && !block(d, at, TAG('R', 'D', 'S', 'K'), w->b); at++);
        if (at < 16) {
            const u32 file_system_list = w->b[8];
            at = w->b[7];
            if (r) add_file_systems(d, r, file_system_list, w->b, &w->l);
            for (int i = 0; at != NONE && i < 64 && block(d, at, TAG('P', 'A', 'R', 'T'), w->b); i++, at = w->b[4]) {
                const u8 *name = (u8 *)&w->b[9];
                const u32 entries = w->b[32] < 19 ? w->b[32] : 19;
                if (w->b[5] & 2 || !name[0] || name[0] > 30) continue;           // not to be mounted
                copy(w->name, name + 1, name[0]); w->name[name[0]] = 0;
                clear(w->p.env, sizeof w->p.env);
                w->p.flags = w->b[8];
                copy(w->p.env, &w->b[32], (entries + 1) << 2); w->p.env[E_TABLE] = entries;
                mount(d, expansion, r, &w->p, w->b[5] & 1, config_dev);
            }
        } else if (!transfer(d, 0, 0, 1, (u8 *)w->b) && w->b[0] >> 8 == TAG(0, 'D', 'O', 'S')) {
            u32 *e = w->p.env;
            copy(w->name, "DH0", 4);
            e[E_TABLE] = 16; e[E_BLOCK] = 128; e[E_SURFACES] = 1; e[E_PER_BLOCK] = 1; e[E_TRACK] = 32; e[E_RESERVED] = 2;
            e[E_HIGH] = (d->sectors >> 5) - 1; e[E_BUFFERS] = 30; e[E_MEMORY] = MEMF_PUBLIC; e[E_MAX] = 0x1FE00;
            e[E_MASK] = 0x7FFFFFFE; e[E_TYPE] = w->b[0];
            mount(d, expansion, r, &w->p, 1, config_dev);
        }
    }
    if (w) FreeMem(w, sizeof *w);
    if (expansion) CloseLibrary(expansion);
}

// Start. ----------------------------------------------------------------------------------------
enum { VECTORS = 6 };
void driver_init(void *exec, u8 *board, const char *name, const char *id, u8 *config_dev) {
    volatile u8 *ata = board + 0x8000;
    u8 *memory;
    struct Disk *d;
    u16 info[256];
    if (*(volatile u16 *)(ata + STATUS) == 0x7FFF) return;           // no disk in the drive
    if (!(memory = AllocMem(sizeof *d + VECTORS * 6, MEMF_PUBLIC | MEMF_CLEAR))) return;
    d = (struct Disk *)(memory + VECTORS * 6);
    d->exec = exec;
    d->irq.ata = ata;
    ata[CONTROL] = 0x00;
    while (ata[CONTROL] & BSY);
    ata[DEVICE] = 0xE0; ata[COMMAND] = 0xEC;                         // IDENTIFY DEVICE
    if (finished(d) & ERR) goto fail;
    read_words(ata, info, 1);
#define WORD(n) (u16)(info[n] >> 8 | info[n] << 8)
    d->cylinders = WORD(1); d->heads = WORD(3); d->spt = WORD(6);
    d->sectors = (u32)WORD(61) << 16 | WORD(60);
    d->multiple = 16;
    if (simple_command(d, 16, 0xC6)) goto fail;                      // SET MULTIPLE MODE

    // The device: jumps below the structure, the last function lowest.
    {
        u8 *jump = (u8 *)d;
#define VECTOR(f) (jump -= 6, *(u16 *)jump = 0x4EF9, *(void **)(jump + 2) = (void *)(f))
        VECTOR(open_entry); VECTOR(close_entry); VECTOR(null_entry); VECTOR(null_entry); VECTOR(begin_entry);
        VECTOR(abort_entry);
    }
    d->library.node.type = NT_DEVICE; d->library.node.name = name;
    d->library.flags = 2;                                            // LIBF_CHANGED: Exec makes the checksum
    d->library.neg_size = VECTORS * 6; d->library.pos_size = sizeof *d;
    d->library.version = 1; d->library.id = id;
    if (((struct Library *)exec)->version >= 37) CacheClearU();

    d->port.node.type = NT_MSGPORT; d->port.node.name = name;
    d->port.sig_bit = 16; d->port.sig_task = &d->task;
    d->port.list.head = (struct Node *)&d->port.list.tail; d->port.list.tail_pred = (struct Node *)&d->port.list.head;

    d->irq.task = &d->task; d->irq.signals = SIG_DRIVE;
    d->server.node.type = NT_INTERRUPT; d->server.node.name = name;
    d->server.data = &d->irq; d->server.code = irq_entry;

    mount_all(d, config_dev);
    config_dev[14] &= ~2;                                            // CDF_CONFIGME: it has a driver

    {
        struct Task *t = &d->task;
        u32 *top = d->stack + sizeof d->stack / 4;
        t->node.type = NT_TASK; t->node.pri = 5; t->node.name = name;
        t->mem_entry.head = (struct Node *)&t->mem_entry.tail; t->mem_entry.tail_pred = (struct Node *)&t->mem_entry.head;
        t->sp_lower = d->stack; t->sp_upper = top;
        *--top = (u32)d;
        t->sp_reg = top;
        t->sig_alloc = 0xFFFF | SIG_REQUEST | SIG_DRIVE;
        d->running = 1;
        AddIntServer(3, &d->server);
        *(volatile u16 *)(ata + IRQ) = 0x8000;
        AddTask(exec, t, task_entry);
        t->sig_alloc |= SIG_REQUEST | SIG_DRIVE;
    }
    AddDevice(d);
    return;
fail:
    FreeMem(memory, sizeof *d + VECTORS * 6);
}
