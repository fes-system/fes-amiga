| SPDX-License-Identifier: GPL-3.0-or-later
| The frame of an Amiga library around card.c, and what hands Picasso96's arguments, which come in registers, to C.
	.text
	moveq	#-1,%d0				| it is not a program
	rts
	.balign	2
tag:	.word	0x4AFC
	.long	tag, end
	.byte	0x80, 1, 9, 0			| made by its table; version; a library; priority
	.long	name, ident, table
table:	.long	40, vectors, 0, start
vectors: .long	open, close, expunge, nothing, find, begin, -1
name:	.asciz	"AmigaNext.card"
ident:	.asciz	"AmigaNext.card 1.0 (30.12.2026)\r\n"
	.balign	4
| In: d0 the library, a0 its segments, a6 exec.
start:	move.l	%a5,-(%sp)
	move.l	%d0,%a5
	move.b	#9,8(%a5)
	lea	name(%pc),%a0
	move.l	%a0,10(%a5)
	move.b	#6,14(%a5)			| its checksum changes
	move.l	#0x00010000,20(%a5)
	lea	ident(%pc),%a0
	move.l	%a0,24(%a5)
	move.l	%a5,%d0
	move.l	(%sp)+,%a5
	rts
open:	move.l	%a6,%d0
	addq.w	#1,32(%a6)
	rts
close:	subq.w	#1,32(%a6)
| It stays. A display that is up needs it.
expunge:
nothing: moveq	#0,%d0
	rts

| Every function gets a pointer to the registers d0 to d7 and a0 to a6, and may change them. If it puts an address
| after them, that function takes over with the registers as they came.
	.macro	call label, function
	.globl	\label
\label:	clr.l	-(%sp)
	movem.l	%d0-%d7/%a0-%a6,-(%sp)
	pea	(%sp)
	bsr.l	\function
	addq.l	#4,%sp
	movem.l	(%sp)+,%d0-%d7/%a0-%a6
	tst.l	(%sp)
	beq.s	1f
	rts					| to that address
1:	addq.l	#4,%sp
	rts
	.endm
	call	find, FindCard
	call	begin, InitCard
	call	r_nothing, Nothing
	call	r_switch, SetSwitch
	call	r_display, SetDisplay
	call	r_mode, SetGC
	call	r_panning, SetPanning
	call	r_row, CalculateBytesPerRow
	call	r_memory, CalculateMemory
	call	r_formats, GetCompatibleFormats
	call	r_resolve, ResolvePixelClock
	call	r_clock, GetPixelClock
	call	r_vsync, WaitVerticalSync
	call	r_wait, WaitBlitter
	call	r_fill, FillRect
	call	r_blit, BlitRect
	call	r_blit_all, BlitRectNoMaskComplete

| exec's and expansion's functions that card.c needs.
	.globl	open_library, close_library, find_board
open_library:					| (name)
	move.l	%a6,-(%sp)
	move.l	8(%sp),%a1
	moveq	#0,%d0
	move.l	4.w,%a6
	jsr	-552(%a6)
	move.l	(%sp)+,%a6
	rts
close_library:					| (library)
	move.l	%a6,-(%sp)
	move.l	8(%sp),%a1
	move.l	4.w,%a6
	jsr	-414(%a6)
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
