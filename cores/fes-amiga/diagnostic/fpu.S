| SPDX-License-Identifier: GPL-3.0-or-later
| u32 fpu(void): 0 if there is no FPU, 1 if the 68882 computes, converts and traps as it should, otherwise 2.
| Only a machine with a 68020 or later may call it.
| u32 fpu040(void): the same for a 68040's FPU, which leaves FSIN and FETOX to software.
        .cpu    68030
        .equ    LINE_F, 0x2c
        .equ    ZERO_DIVIDE, 0xc8
        .text
        .globl  fpu, fpu040
fpu:    move.l  LINE_F.w,-(%sp)
        move.l  ZERO_DIVIDE.w,-(%sp)
        move.l  %sp,%a0
        moveq   #0,%d0                  | nobody answers: line F
        lea     9f(%pc),%a1
        move.l  %a1,LINE_F.w
        fnop
        moveq   #2,%d0

        | sin 1 * sqrt 2 + exp 0.5 / 3
        fmove.l #0,%fpcr
        fmove.l #1,%fp0
        fsin.x  %fp0,%fp1
        fsqrt.l #2,%fp2
        fmul.x  %fp2,%fp1
        fetox.s #0x3f000000,%fp3
        fdiv.l  #3,%fp3
        fadd.x  %fp3,%fp1
        fmove.x %fp1,-(%sp)
        cmpi.l  #0x3fff0000,(%sp)+
        bne.s   9f
        cmpi.l  #0xdeaaff69,(%sp)+
        bne.s   9f
        move.l  (%sp)+,%d1              | the last places may differ
        subi.l  #0xe3c2b10d - 16,%d1
        cmpi.l  #32,%d1
        bhi.s   9f
        fmove.p %fp1,-(%sp){#17}
        cmpi.l  #0x00000001,(%sp)+
        bne.s   9f
        cmpi.l  #0x73959343,(%sp)+
        bne.s   9f
        cmpi.l  #0x59588146,(%sp)+
        bne.s   9f

        | Dividing by zero traps at the next instruction, once.
        lea     8f(%pc),%a1
        move.l  %a1,ZERO_DIVIDE.w
        moveq   #0,%d1
        fmove.l #0x0400,%fpcr
        fdiv.w  #0,%fp1
        fnop
        fnop
        fmove.l #0,%fpcr
        subq.l  #1,%d1
        bne.s   9f
        moveq   #1,%d0
9:      move.l  %a0,%sp
        move.l  (%sp)+,ZERO_DIVIDE.w
        move.l  (%sp)+,LINE_F.w
        rts
8:      addq.l  #1,%d1
        fsave   -(%sp)
        cmpi.w  #0x1f38,(%sp)           | the 68882's idle frame
        bne.s   9b
        bset    #3,0x38(%sp)            | the exception is dealt with
        frestore (%sp)+
        rte

fpu040: move.l  LINE_F.w,-(%sp)
        move.l  ZERO_DIVIDE.w,-(%sp)
        move.l  %sp,%a0
        moveq   #0,%d0
        lea     9f(%pc),%a1
        move.l  %a1,LINE_F.w
        fnop
        moveq   #2,%d0

        | (sqrt 2)^2 / 7 + sqrt 3, to the last bit
        fmove.l #0,%fpcr
        fsqrt.l #2,%fp1
        fmul.x  %fp1,%fp1
        fdiv.l  #7,%fp1
        fsqrt.l #3,%fp2
        fadd.x  %fp2,%fp1
        fmove.x %fp1,-(%sp)
        cmpi.l  #0x40000000,(%sp)+
        bne.s   9f
        cmpi.l  #0x81231033,(%sp)+
        bne.s   9f
        cmpi.l  #0xaa573c18,(%sp)+
        bne.s   9f

        | FSIN goes to software, with its state in a frame.
        lea     7f(%pc),%a1
        move.l  %a1,LINE_F.w
        moveq   #0,%d1
        fsin.x  %fp1,%fp3
        fnop
        subq.l  #1,%d1
        bne.s   9f

        | Dividing by zero traps at the next instruction, once.
        lea     8f(%pc),%a1
        move.l  %a1,ZERO_DIVIDE.w
        moveq   #0,%d1
        fmove.l #0x0400,%fpcr
        fdiv.w  #0,%fp1
        fnop
        fnop
        subq.l  #1,%d1
        bne.s   9f
        moveq   #1,%d0
9:      move.l  %a0,%sp
        move.l  (%sp)+,ZERO_DIVIDE.w
        move.l  (%sp)+,LINE_F.w
        rts
7:      cmpi.w  #0x202c,6(%sp)          | an instruction without hardware
        bne.s   9b
        move.l  %sp,%a1
        fsave   -(%sp)
        cmpi.w  #0x4130,(%sp)           | the 68040's frame for it
        bne.s   9b
        move.l  %a1,%sp
        addq.l  #1,%d1
        rte
8:      addq.l  #1,%d1
        fmove.l #0,%fpcr
        rte
