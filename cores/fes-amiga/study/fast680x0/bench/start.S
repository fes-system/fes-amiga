	.text
	.globl _start
_start:	| memory at 07000000, stack set by the vector
	move.l	#0x07F00000,%sp
	move.l	#CACR,%d0
	movec	%d0,%cacr
	jsr	main
	move.l	%d0,0x00BFE008
1:	bra.s	1b
