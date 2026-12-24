// SPDX-License-Identifier: GPL-3.0-or-later
// Custom-chip register addresses as they appear on the register address bus:
// bits 8 to 1 of the offset from DFF000, so half the documented byte offset.
// Source: Amiga Hardware Reference Manual, register summary.
package amiga_pkg;
    // The machine divides every colour clock (CCK, 280 ns) into eight phases of
    // the 28 MHz clock. The chip-bus slot is decided in phase 0, its address is
    // on the bus from phase 1, read data must be valid from phase 5, and
    // registers commit at the end of phase 7.
    typedef logic [8:1] rga_t;

    // Which generation a chip belongs to. A module takes it as an input that is
    // held constant, so what a machine does not use falls away in synthesis. The
    // names are in order: a feature that ECS brought is there if type >= ECS.
    typedef enum logic [1:0] {OCS = 2'd0, ECS = 2'd1, AGA = 2'd2} chipset_t;

    localparam rga_t
        R_BLTDDAT = 8'h00, R_DMACONR = 8'h01, R_VPOSR   = 8'h02,
        R_VHPOSR  = 8'h03, R_DSKDATR = 8'h04, R_JOY0DAT = 8'h05,
        R_JOY1DAT = 8'h06, R_CLXDAT  = 8'h07, R_ADKCONR = 8'h08,
        R_POT0DAT = 8'h09, R_POT1DAT = 8'h0A, R_POTINP  = 8'h0B,
        R_SERDATR = 8'h0C, R_DSKBYTR = 8'h0D, R_INTENAR = 8'h0E,
        R_INTREQR = 8'h0F, R_DSKPTH  = 8'h10, R_DSKPTL  = 8'h11,
        R_DSKLEN  = 8'h12, R_DSKDAT  = 8'h13, R_REFPTR  = 8'h14,
        R_VPOSW   = 8'h15, R_VHPOSW  = 8'h16, R_COPCON  = 8'h17,
        R_SERDAT  = 8'h18, R_SERPER  = 8'h19, R_POTGO   = 8'h1A,
        R_JOYTEST = 8'h1B, R_STREQU  = 8'h1C, R_STRVBL  = 8'h1D,
        R_STRHOR  = 8'h1E, R_STRLONG = 8'h1F, R_BLTCON0 = 8'h20,
        R_BLTCON1 = 8'h21, R_BLTAFWM = 8'h22, R_BLTALWM = 8'h23,
        R_BLTCPTH = 8'h24, R_BLTCPTL = 8'h25, R_BLTBPTH = 8'h26,
        R_BLTBPTL = 8'h27, R_BLTAPTH = 8'h28, R_BLTAPTL = 8'h29,
        R_BLTDPTH = 8'h2A, R_BLTDPTL = 8'h2B, R_BLTSIZE = 8'h2C,
        R_BLTCON0L = 8'h2D, R_BLTSIZV = 8'h2E, R_BLTSIZH = 8'h2F,
        R_BLTCMOD = 8'h30, R_BLTBMOD = 8'h31, R_BLTAMOD = 8'h32,
        R_BLTDMOD = 8'h33, R_BLTCDAT = 8'h38, R_BLTBDAT = 8'h39,
        R_BLTADAT = 8'h3A, R_DENISEID = 8'h3E, R_DSKSYNC = 8'h3F, R_COP1LCH = 8'h40,
        R_COP1LCL = 8'h41, R_COP2LCH = 8'h42, R_COP2LCL = 8'h43,
        R_COPJMP1 = 8'h44, R_COPJMP2 = 8'h45, R_COPINS  = 8'h46,
        R_DIWSTRT = 8'h47, R_DIWSTOP = 8'h48, R_DDFSTRT = 8'h49,
        R_DDFSTOP = 8'h4A, R_DMACON  = 8'h4B, R_CLXCON  = 8'h4C,
        R_INTENA  = 8'h4D, R_INTREQ  = 8'h4E, R_ADKCON  = 8'h4F,
        R_AUD0    = 8'h50, R_BPL1PTH = 8'h70, R_BPLCON0 = 8'h80,
        R_BPLCON1 = 8'h81, R_BPLCON2 = 8'h82, R_BPLCON3 = 8'h83, R_BPLCON4 = 8'h86, R_CLXCON2 = 8'h87, R_BPL1MOD = 8'h84,
        R_BPL2MOD = 8'h85, R_BPL1DAT = 8'h88, R_SPR0PTH = 8'h90,
        R_SPR0POS = 8'hA0, R_COLOR00 = 8'hC0,
        R_HTOTAL  = 8'hE0, R_HSSTOP  = 8'hE1, R_HBSTRT  = 8'hE2,
        R_HBSTOP  = 8'hE3, R_VTOTAL  = 8'hE4, R_VSSTOP  = 8'hE5,
        R_VBSTRT  = 8'hE6, R_VBSTOP  = 8'hE7, R_BEAMCON0 = 8'hEE,
        R_HSSTRT  = 8'hEF, R_VSSTRT  = 8'hF0, R_HCENTER = 8'hF1,
        R_DIWHIGH = 8'hF2, R_FMODE   = 8'hFE, R_NONE    = 8'hFF;
endpackage
