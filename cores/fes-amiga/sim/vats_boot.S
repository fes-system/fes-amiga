| SPDX-License-Identifier: GPL-3.0-or-later
| Starts a vAmigaTS test. It puts the machine in the state in which a boot block
| finds it (interrupts on, display off, user mode) and jumps to the program that
| vats_tb.cpp has put in chip RAM. It stands in for Kickstart, contains none of
| it, and offers no system calls.
        .text
        .org    0
        .long   0x0006e000              | initial SSP
        .long   0x00f80100              | initial PC
        .org    0x100
start:  lea     0x00bfe001,%a0
        move.b  #3,0x200(%a0)           | CIA A DDRA: OVL and LED are outputs
        move.b  #0,(%a0)                | overlay off, LED bright
        lea     0x00dff000,%a5
        move.w  #0x7fff,%d0
        move.w  %d0,0x9a(%a5)
        move.w  %d0,0x9c(%a5)
        move.w  %d0,0x96(%a5)
        | Vectors: everything returns, autovectors acknowledge first.
        lea     8.w,%a0
        lea     trap(%pc),%a1
        move.w  #253,%d1
1:      move.l  %a1,(%a0)+
        dbra    %d1,1b
        lea     0x64.w,%a0
        lea     ack(%pc),%a1
        moveq   #6,%d1
2:      move.l  %a1,(%a0)+
        dbra    %d1,2b
        lea     system(%pc),%a0         | any call through a6 returns at once
        move.l  %a0,4.w
        move.w  #0x0200,0x100(%a5)
        clr.w   0x102(%a5)
        move.w  #0x0024,0x104(%a5)
        clr.w   0x108(%a5)
        clr.w   0x10a(%a5)
        move.w  #0x2c81,0x8e(%a5)       | the system's default display window
        move.w  #0xf4c1,0x90(%a5)
        move.w  #0x0038,0x92(%a5)
        move.w  #0x00d0,0x94(%a5)
        move.w  #0x0fff,0x180(%a5)
        move.w  #0x4489,0x7e(%a5)
        move.w  #0x7f00,0x9e(%a5)
        move.w  #0x9100,0x9e(%a5)
        move.l  #0x5555aaaa,0x70(%a5)   | what the system's boot screen leaves in
        move.w  #0xaaaa,0x74(%a5)       | BLTCDAT, BLTBDAT and BLTADAT
        | The system leaves its Copper list running, which points the sprites at
        | blank data in every frame. Nothing is on display yet, so bitplane and
        | sprite DMA are off.
        lea     coplist(%pc),%a0
        lea     0x600.w,%a1
        move.l  %a1,0x80(%a5)
        move.l  %a1,0x84(%a5)
        moveq   #17,%d1
3:      move.l  (%a0)+,(%a1)+
        dbra    %d1,3b
        move.w  #0x82d0,0x96(%a5)       | Copper, blitter and disk
        move.w  #0x0f00,0x34(%a5)       | the mouse buttons are read this way
        move.w  #0xe02e,0x9a(%a5)       | the levels a booted system enables
        move.b  #0xff,0x00bfd000        | CIA B port A: outputs high
        move.b  #0xc0,0x00bfd200        | DTR and RTS are outputs
        move.b  #0xff,0x00bfd100        | drives deselected, motors off
        move.b  #0xff,0x00bfd300        | CIA B DDRB: the drive lines
        move.b  #0x04,0x00bfda00        | both event counters run, with a value
        move.b  #0,0x00bfd800           | well away from the alarm register's 0
        move.b  #0x04,0x00bfea01
        move.b  #0,0x00bfe801
        lea     0x0006c000,%a0
        move.l  %a0,%usp
        lea     0x0006b000,%a1
        move.l  0x7f0.w,%a5             | entry point left by the bench
        move.l  4.w,%a6
        move.w  #0x0010,%sr             | the system leaves X set
        jmp     (%a5)
ack:    move.w  #0x3fff,0x00dff09c
trap:   rte
coplist:
        .irp    reg, 0x120, 0x124, 0x128, 0x12c, 0x130, 0x134, 0x138, 0x13c
        .word   \reg, 0, \reg + 2, 0x0640
        .endr
        .long   0xfffffffe, 0           | the end, and the blank sprite
        | Library vectors, six bytes apart below the base. Every call returns the
        | base, so OpenLibrary() succeeds and hands out this same table.
        .balign 4
        .rept   168
        move.l  4.w,%d0
        rts
        .endr
system: .fill   0x240, 1, 0
