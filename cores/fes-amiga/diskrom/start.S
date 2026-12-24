| SPDX-License-Identifier: GPL-3.0-or-later
| Head of the disk controller's boot ROM: what Kickstart looks at itself, and
| the entry points whose arguments come in registers. The rest is driver.c.
|
| The program runs where it lies, on the board, and is position independent.
| Kickstart copies only copy_start to copy_end into RAM, while it configures the
| boards. It calls diag_entry there, later finds the Resident in the copy and
| calls its init, and to boot from one of our partitions with 1.3 it calls
| boot_entry.
    .text
    .globl start
start:
    .ascii  "FES disk ROM 1.0"
copy_start:                                 | struct DiagArea, at 0x10
    .byte   0x90                            | DAC_WORDWIDE | DAC_CONFIGTIME
    .byte   0
    .word   copy_end - copy_start
    .word   diag_entry - copy_start
    .word   boot_entry - copy_start
    .word   name - copy_start
    .word   0, 0

resident:                                   | addresses count from copy_start until diag_entry
    .word   0x4AFC
tag_self:   .long   resident - copy_start
tag_end:    .long   copy_end - copy_start
    .byte   1                               | RTF_COLDSTART
    .byte   1                               | version
    .byte   3                               | NT_DEVICE
    .byte   20                              | priority
tag_name:   .long   name - copy_start
tag_id:     .long   id - copy_start
tag_init:   .long   init_entry - copy_start
board:      .long   0
config_dev: .long   0
name:   .asciz  "fesdisk.device"
id:     .asciz  "fesdisk 1.0 (24.12.2026)\r\n"
dos:    .asciz  "dos.library"
    .even

| A0 the board, A2 the copy, A3 its ConfigDev. Not zero: keep the copy.
diag_entry:
    lea     board(%pc),%a1
    move.l  %a0,(%a1)+
    move.l  %a3,(%a1)
    move.l  %a2,%d0
    lea     tag_self(%pc),%a1
    add.l   %d0,(%a1)+
    add.l   %d0,(%a1)
    lea     tag_name(%pc),%a1
    add.l   %d0,(%a1)+
    add.l   %d0,(%a1)+
    add.l   %d0,(%a1)
    moveq   #1,%d0
    rts

| Kickstart 1.3 has read our partition's boot block or knows that it need not.
boot_entry:
    lea     dos(%pc),%a1
    jsr     -96(%a6)                        | FindResident
    tst.l   %d0
    beq.s   1f
    move.l  %d0,%a0
    move.l  22(%a0),%a0                     | rt_Init
    jmp     (%a0)
1:  rts

| A6 ExecBase. The driver starts here, in RAM, and goes on in the ROM.
init_entry:
    move.l  board(%pc),%a0
    move.l  config_dev(%pc),-(%sp)
    pea     id(%pc)
    pea     name(%pc)
    move.l  %a0,-(%sp)
    move.l  %a6,-(%sp)
    add.l   #driver_init,%a0
    jsr     (%a0)
    lea     20(%sp),%sp
    moveq   #0,%d0
    rts
    .balign 4
copy_end:

| The device's functions: A6 the device, A1 the request.
    .globl  open_entry, close_entry, null_entry, begin_entry, abort_entry, task_entry, irq_entry
open_entry:
    move.l  %d0,-(%sp)
    move.l  %a1,-(%sp)
    move.l  %a6,-(%sp)
    bsr.w   device_open
    lea     12(%sp),%sp
    rts
close_entry:
    move.l  %a6,-(%sp)
    bsr.w   device_close
    addq.l  #4,%sp
null_entry:
    moveq   #0,%d0
    rts
begin_entry:
    move.l  %a1,-(%sp)
    move.l  %a6,-(%sp)
    bsr.w   device_begin
    addq.l  #8,%sp
    rts
abort_entry:
    moveq   #-3,%d0                         | too late: requests don't wait long
    rts

| The driver's task. Exec starts it with the device on the stack.
task_entry:
    move.l  4(%sp),-(%sp)
    bsr.w   device_task                     | never comes back

| Interrupt server on INT2. A1 points to {ATA registers, task, signals, status}.
| Reading the drive's status takes its interrupt back.
irq_entry:
    move.l  (%a1),%a0
    tst.w   0x4000(%a0)
    bpl.s   1f
    move.b  0x1C(%a0),12(%a1)
    move.l  8(%a1),%d0
    move.l  4(%a1),%a1
    move.l  4.w,%a6
    jsr     -324(%a6)                       | Signal
    moveq   #1,%d0
    rts
1:  moveq   #0,%d0
    rts

| read_words(port, buffer, sectors), write_words(port, buffer, sectors). The data
| register is there twice in four bytes, so a long word is two words of the disk.
    .globl  read_words, write_words
read_words:
    move.l  4(%sp),%a0
    move.l  8(%sp),%a1
    move.l  12(%sp),%d0
    lsl.w   #3,%d0
    subq.w  #1,%d0
1:  .rept   16
    move.l  (%a0),(%a1)+
    .endr
    dbra    %d0,1b
    rts
write_words:
    move.l  4(%sp),%a1
    move.l  8(%sp),%a0
    move.l  12(%sp),%d0
    lsl.w   #3,%d0
    subq.w  #1,%d0
1:  .rept   16
    move.l  (%a0)+,(%a1)
    .endr
    dbra    %d0,1b
    rts
