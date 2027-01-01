| SPDX-License-Identifier: GPL-3.0-or-later
| The frame of an Amiga library around audio.c: what AHI calls, with its arguments in registers, and the two interrupts.
	.text
	moveq	#-1,%d0				| it is not a program
	rts
	.balign	2
tag:	.word	0x4AFC
	.long	tag, end
	.byte	0x80, 6, 9, 0			| made by its table; version; a library; priority
	.long	name, ident, table
table:	.long	40, vectors, 0, start
vectors: .long	open, close, expunge, nothing
	.long	allocate, release, disable, enable, begin, nothing, stop	| AHIsub_AllocAudio to Stop
	.long	unknown, unknown, unknown, unknown, unknown, unknown	| SetVol to UnloadSound: AHI does these itself
	.long	attribute, nothing, -1		| GetAttr, HardwareControl
name:	.asciz	"amiganext.audio"
ident:	.asciz	"amiganext.audio 6.0 (1.1.2027)\r\n"
	.globl	ident
	.balign	4
| In: d0 the library, a0 its segments, a6 exec.
start:	move.l	%a5,-(%sp)
	move.l	%d0,%a5
	move.b	#9,8(%a5)
	lea	name(%pc),%a0
	move.l	%a0,10(%a5)
	move.b	#6,14(%a5)			| its checksum changes
	move.l	#0x00060000,20(%a5)
	lea	ident(%pc),%a0
	move.l	%a0,24(%a5)
	move.l	%a5,%d0
	move.l	(%sp)+,%a5
	rts
| Without the board it doesn't open, and AHI doesn't offer its modes.
open:	move.l	%d2,-(%sp)
	bsr.l	FindSound
	move.l	(%sp)+,%d2
	tst.l	%d0
	beq.s	1f
	move.l	%a6,%d0
	addq.w	#1,32(%a6)
1:	rts
close:	subq.w	#1,32(%a6)
| It stays.
expunge:
nothing: moveq	#0,%d0
	rts
unknown: moveq	#-1,%d0
	rts

allocate: move.l %a2,-(%sp)
	bsr.l	AllocAudio
	addq.l	#4,%sp
	rts
release: move.l	%a2,-(%sp)
	bsr.l	FreeAudio
	addq.l	#4,%sp
	rts
begin:	move.l	%a2,-(%sp)
	move.l	%d0,-(%sp)
	bsr.l	Start
	addq.l	#8,%sp
	rts
stop:	move.l	%d0,-(%sp)
	bsr.l	Stop
	addq.l	#4,%sp
	moveq	#0,%d0
	rts
attribute: move.l %d2,-(%sp)
	move.l	%d1,-(%sp)
	move.l	%d0,-(%sp)
	bsr.l	GetAttr
	lea	12(%sp),%sp
	rts
disable: move.w	#-120,%d0
	bra.s	1f
enable:	move.w	#-126,%d0
1:	move.l	%a6,-(%sp)
	move.l	4.w,%a6
	jsr	(%a6,%d0.w)
	move.l	(%sp)+,%a6
	rts

| The interrupt, INT6. In: a1 the sound registers. It turns itself off and lets the software interrupt fill the queue.
| Others use this line as well, so the system always goes on to the next one.
	.globl	interrupt, fill
interrupt:
	move.l	12(%a1),%d0			| the registers answer long words only
	btst	#30,%d0
	beq.s	1f
	moveq	#1,%d0
	move.l	%d0,4(%a1)
	lea	soft,%a1
	move.l	4.w,%a6
	jsr	-180(%a6)			| Cause
1:	moveq	#0,%d0
	rts
fill:	movem.l	%d2-%d7/%a2-%a6,-(%sp)
	bsr.l	Fill
	movem.l	(%sp)+,%d2-%d7/%a2-%a6
	rts

| (hook, object, message)
	.globl	call_hook
call_hook:
	move.l	%a2,-(%sp)
	move.l	8(%sp),%a0
	move.l	12(%sp),%a2
	move.l	16(%sp),%a1
	pea	1f(%pc)
	move.l	8(%a0),-(%sp)
	rts
1:	move.l	(%sp)+,%a2
	rts

| exec's and expansion's functions that audio.c needs.
	.globl	open_library, close_library, find_board, allocate_memory, free_memory, add_server, remove_server
open_library:					| (name)
	move.l	4(%sp),%a1
	moveq	#0,%d0
	move.w	#-552,%d1
	bra.s	exec
close_library:					| (library)
	move.l	4(%sp),%a1
	move.w	#-414,%d1
	bra.s	exec
free_memory:					| (memory)
	move.l	4(%sp),%a1
	move.w	#-690,%d1
	bra.s	exec
add_server:					| (number, interrupt)
	move.l	4(%sp),%d0
	move.l	8(%sp),%a1
	move.w	#-168,%d1
	bra.s	exec
remove_server:					| (number, interrupt)
	move.l	4(%sp),%d0
	move.l	8(%sp),%a1
	move.w	#-174,%d1
exec:	move.l	%a6,-(%sp)
	move.l	4.w,%a6
	jsr	(%a6,%d1.w)
	move.l	(%sp)+,%a6
	rts
allocate_memory:				| (size): public and zero
	move.l	%a6,-(%sp)
	move.l	8(%sp),%d0
	move.l	#0x10001,%d1
	move.l	4.w,%a6
	jsr	-684(%a6)
	move.l	(%sp)+,%a6
	rts
find_board:					| (expansion, maker, product)
	move.l	%a6,-(%sp)
	move.l	8(%sp),%a6
	move.l	12(%sp),%d0
	move.l	16(%sp),%d1
	sub.l	%a0,%a0
	jsr	-72(%a6)
	move.l	(%sp)+,%a6
	rts
