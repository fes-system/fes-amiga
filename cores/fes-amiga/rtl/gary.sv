// SPDX-License-Identifier: GPL-3.0-or-later
// Gary: address decoding, DTACK and VPA for the A500, and Gayle's for the A600.
//
//   000000-1FFFFF  chip RAM; the ROM replaces it while OVL is high
//   200000-9FFFFF  Zorro II space: whatever an expansion board claims
//   A00000-BFFFFF  CIAs: A when A12 is low, B when A13 is low
//   C00000-C7FFFF  trapdoor ("slow") RAM when fitted
//   C80000-DBFFFF, DE0000-DFFFFF  custom registers
//   DC0000-DDFFFF  real-time clock space, nothing fitted
//   E00000-E7FFFF  Kickstart ROM again, or an extension ROM on the side port
//   E80000-EFFFFF  Zorro II configuration space, for the expansion too
//   F80000-FFFFFF  Kickstart ROM
//
// With Gayle these differ:
//   600000-9FFFFF, A00000-A7FFFF  PCMCIA card, none fitted
//   BF0000-BFFFFF  CIAs, and nothing in the rest of A00000-BEFFFF
//   C00000-DFFFFF  only what follows; there is no slow RAM
//   DA0000-DA7FFF  IDE port: CS1 when A12 is high, else CS0; the register is A4 to A2
//   DA8000-DAFFFF, DE1000-DE1FFF  Gayle's registers
//   DF0000-DFFFFF  custom registers
//
// Chip RAM, slow RAM and the custom registers are behind Agnus, so those
// cycles wait for a free slot on the chip bus. Every other access, including
// one to an empty address, ends without wait states.
//
// TAS reads and writes in one address strobe. Its write half still has DTACK
// from the read, so it cannot wait: it gets the chip bus if no DMA wants the
// slot, and is lost if one does. That is why Commodore told programmers never
// to use TAS.
//
// Gary does not see the function codes, so an interrupt acknowledge is an
// ordinary read of FFFFF1 + 2 * level. The last 16 bytes of every Kickstart
// hold the vector numbers 18 to 1F, and that is where the 68000 gets them: the
// Amiga does not use autovectoring.
module gary
(
    input  logic        clk, rst,
    input  logic [2:0]  phase,
    // 68000 bus.
    input  logic [23:1] addr,
    input  logic        as_n, rw,
    output logic        dtack_n, vpa_n, berr_n,
    // Configuration and overlay.
    input  logic        ovl,
    input  logic        slow_ram,        // 512 KiB fitted at C00000
    input  logic        gayle,           // the A600's decoder
    input  logic        ide_wait,
    // Expansion: a board claims the address, and ends the cycle when it is ready.
    input  logic        exp_sel, exp_ready,
    // Chip bus request, held for a whole slot.
    output logic        chip_req, chip_is_reg,
    output logic [21:1] chip_addr,       // bit 21 selects slow RAM
    input  logic        chip_grant,
    // Decodes, valid while the address strobe is low.
    output logic        sel_rom, sel_ciaa, sel_ciab, sel_exp, sel_none,
    output logic        sel_ide, sel_gayle, sel_id
);
    wire start = !as_n;
    wire [4:0] bank = addr[23:19];               // 512 KiB banks

    wire low_2m  = addr[23:21] == 3'b000;
    wire cia     = addr[23:21] == 3'b101 && (!gayle || addr[20:16] == 5'h1F);
    wire slow    = bank == 5'b11000 && slow_ram && !gayle;
    wire rtc     = addr[23:17] == 7'b1101110;     // DC0000-DDFFFF
    wire custom  = gayle ? addr[23:16] == 8'hDF : addr[23:21] == 3'b110 && !slow && !rtc;
    wire ide     = gayle && addr[23:15] == {8'hDA, 1'b0};
    wire regs    = gayle && addr[23:15] == {8'hDA, 1'b1};
    wire id      = gayle && addr[23:12] == 12'hDE1;
    wire rom     = bank == 5'b11111 || bank == 5'b11100 || (low_2m && ovl);
    wire chipram = low_2m && !ovl;
    wire on_chip_bus = chipram || slow || custom;
    wire zorro   = addr[23:21] != 3'b000 && (!addr[23] || addr[23:21] == 3'b100) || bank == 5'b11101;
    wire board   = zorro && exp_sel;

    assign sel_rom  = start && rom;
    assign sel_ciaa = start && cia && !addr[12];
    assign sel_ciab = start && cia && !addr[13];
    assign sel_none = start && !on_chip_bus && !cia && !rom && !board && !ide && !regs && !id;
    assign sel_exp  = start && board;
    assign sel_ide   = start && ide;
    assign sel_gayle = start && regs;
    assign sel_id    = start && id;

    // A cycle is offered to Agnus once per bus cycle; the request is sampled
    // at the end of a slot and competes for the next one.
    logic done, was_read;
    wire  tas_write = was_read && !rw;
    always_ff @(posedge clk)
        if (rst) begin chip_req <= 1'b0; done <= 1'b0; was_read <= 1'b0; end
        else begin
            if (phase == 3'd7) chip_req <= start && on_chip_bus && (tas_write || !done && !chip_grant);
            if (as_n) begin done <= 1'b0; was_read <= 1'b0; end
            else if (chip_grant) begin done <= 1'b1; was_read <= rw; end
        end
    assign chip_is_reg = custom;
    assign chip_addr   = {slow, slow ? 2'b00 : addr[20:19], addr[18:1]};

    assign dtack_n = !(start && (on_chip_bus ? (chip_grant || done) : board ? exp_ready : ide ? !ide_wait : !cia));
    assign vpa_n   = !(start && cia);
    assign berr_n  = 1'b1;
endmodule
