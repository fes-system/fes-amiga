| SPDX-License-Identifier: GPL-3.0-or-later
| Reset, vectors and interrupt entry of the diagnostic ROM.
        .equ    STACK, 0x8000
        .section .reset, "ax"
        .long   STACK
        .long   start
        .long   image_end               | the checksum covers everything up to here
        .long   0                       | set by mkrom.py: the image adds up to FFFFFFFF

        .text
        .globl  start
start:  move.w  #0x2700,%sr
        lea     0x00dff000,%a5
        move.w  #0x7fff,%d0
        move.w  %d0,0x9a(%a5)           | no interrupts, no DMA
        move.w  %d0,0x9c(%a5)
        move.w  %d0,0x96(%a5)
        move.w  #0x0200,0x100(%a5)
        clr.w   0x110(%a5)
        move.w  #0x0444,0x180(%a5)      | grey: running from ROM
        lea     0x00bfe001,%a0
        clr.b   (%a0)                   | RAM instead of ROM at address 0, LED on
        move.b  #3,0x200(%a0)

        | The first 32 KB hold the vectors, the variables and the stack. They are
        | checked before anything uses them, each long word with its own address
        | and then with the complement.
        moveq   #0,%d2
1:      suba.l  %a0,%a0
        move.w  #0x1fff,%d1
2:      move.l  %a0,%d0
        eor.l   %d2,%d0
        move.l  %d0,(%a0)+
        dbra    %d1,2b
        suba.l  %a0,%a0
        move.w  #0x1fff,%d1
3:      move.l  %a0,%d0
        eor.l   %d2,%d0
        cmp.l   (%a0)+,%d0
        dbne    %d1,3b
        bne.s   dead
        not.l   %d2
        bne.s   1b

        lea     0.w,%a0                 | clear them again
        move.w  #0x1fff,%d1
4:      clr.l   (%a0)+
        dbra    %d1,4b
        lea     8.w,%a0
        lea     exceptions(%pc),%a1
        moveq   #61,%d1
5:      move.l  %a1,(%a0)+
        addq.l  #4,%a1
        dbra    %d1,5b
        lea     0x64.w,%a0
        lea     levels(%pc),%a1
        moveq   #5,%d1
6:      move.l  %a1,(%a0)+
        addq.l  #8,%a1
        dbra    %d1,6b
        jsr     main

        | Chip RAM is broken: a red screen, and the LED flashes.
dead:   move.w  #0x0f00,0x180(%a5)
        bchg    #1,0x00bfe001
        move.w  #0xffff,%d1
7:      move.w  (%a5),%d0
        dbra    %d1,7b
        bra.s   dead

        | Interrupt levels 1 to 6: eight bytes each.
levels: .irp    n, 1, 2, 3, 4, 5, 6
        move.w  #\n,-(%sp)
        bra.w   interrupt
        .endr
interrupt:
        movem.l %d0-%d1/%a0-%a1,-(%sp)
        moveq   #0,%d0
        move.w  16(%sp),%d0
        move.l  %d0,-(%sp)
        jsr     irq
        addq.l  #4,%sp
        movem.l (%sp)+,%d0-%d1/%a0-%a1
        addq.l  #2,%sp
        rte

        | Every other vector from 2 to 63: four bytes each.
exceptions:
        .rept   62
        bsr.w   exception
        .endr
exception:
        move.w  #0x2700,%sr
        move.l  (%sp)+,%d0
        subi.l  #exceptions - 4,%d0
        lsr.l   #2,%d0                  | the vector number
        move.l  %sp,-(%sp)
        move.l  %d0,-(%sp)
        jsr     trapped

        | u32 spin(u16 n): n + 1 rounds of ten clocks, and as fast as ROM allows.
        .globl  spin
spin:   move.l  4(%sp),%d0
8:      dbra    %d0,8b
        rts

        | u32 slow_ram(const u32 *pattern): fills the 512 KB at C00000 with 13 long
        | words, over and over, and checks them. 13 is odd, so a stuck address line
        | shows. Returns the first bad address, or 0.
        .globl  slow_ram
slow_ram:
        movem.l %d2-%d7/%a2-%a6,-(%sp)
        move.l  48(%sp),%a0
        movem.l (%a0),%d0-%d6/%a1-%a6
        lea     0x00c00000,%a0
        move.w  #0x80000 / 52 - 1,%d7
9:      movem.l %d0-%d6/%a1-%a6,(%a0)
        lea     52(%a0),%a0
        dbra    %d7,9b
        movem.l %d0-%d5,(%a0)           | the last 24 bytes
        lea     0x00c00000,%a0
        move.w  #0x80000 / 52 - 1,%d7
10:     .irp    r, d0, d1, d2, d3, d4, d5, d6, a1, a2, a3, a4, a5, a6
        cmp.l   (%a0)+,%\r
        bne.s   11f
        .endr
        dbra    %d7,10b
        .irp    r, d0, d1, d2, d3, d4, d5
        cmp.l   (%a0)+,%\r
        bne.s   11f
        .endr
        lea     4.w,%a0
11:     subq.l  #4,%a0
        move.l  %a0,%d0
        movem.l (%sp)+,%d2-%d7/%a2-%a6
        rts

        | u32 lost(u32 address): reads a byte where nothing answers. Returns it, or
        | 0x100 if that ended in a bus error. Interrupts are off.
        .globl  lost
lost:   move.l  4(%sp),%a0
        move.l  8.w,%d1
        lea     12f(%pc),%a1
        move.l  %a1,8.w
        move.l  %sp,%a1
        moveq   #0,%d0
        move.b  (%a0),%d0
        bra.s   13f
12:     move.l  %a1,%sp                 | without the frame
        move.w  #0x100,%d0
13:     move.l  %d1,8.w
        rts
