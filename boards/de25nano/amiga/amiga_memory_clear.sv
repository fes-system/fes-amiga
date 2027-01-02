// SPDX-License-Identifier: GPL-3.0-or-later
// Empties the machine's RAM after the FPGA is configured, as switching a real Amiga off does.
//
// The SDRAM keeps its contents while another core, or the same one again, is loaded.
// Kickstart would find the last game's ExecBase in it and call that game's reset hooks.
//
// The machine is held meanwhile, so its slot on the chip bus is free. The Kickstart arrives
// in the other slot at the same time, and its place is left out. A reset from the keyboard
// or a hold by the host doesn't come here, so memory survives those.
module amiga_memory_clear
    import amiga_board_pkg::*;
#(
    parameter int HALFWORDS                 // that one chip bus access writes
) (
    input  logic        clk,
    input  logic        rst,                // until the SDRAM is set up
    input  logic [2:0]  phase,
    input  logic        pause,              // the SDRAM takes nothing
    output logic        busy = 1'b1,        // write zeros to addr in every phase 1
    output logic [24:0] addr
);
    localparam logic [24:0] RAM_LAST  = RAM_BASE + RAM_SIZE - 25'(HALFWORDS);
    localparam logic [24:0] FAST_LAST = FAST_BASE + FAST_SIZE - 25'(HALFWORDS);
    always_ff @(posedge clk)
        if (rst) begin
            busy <= 1'b1; addr <= RAM_BASE;
        end else if (busy && phase == 3'd1 && !pause) begin
            addr <= addr == RAM_LAST ? FAST_BASE : addr + 25'(HALFWORDS);
            busy <= addr != FAST_LAST;
        end
endmodule
