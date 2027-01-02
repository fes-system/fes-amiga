// SPDX-License-Identifier: GPL-3.0-or-later
// What programs see of the A4000's Fat Gary and Ramsey: their registers, and what
// becomes of a bus cycle that nobody answers.
//
//   DE0000  bit 7  such a cycle ends in a bus error (1), or as if something had answered (0)
//   DE0001  bit 7  it never ends (1)
//   DE0002  bit 7  the power has just come on; any write clears it, and a reset doesn't set it
//   DE0003         Ramsey's control of the fast RAM: 7 test, 6 and 5 refresh rate, 4 skip,
//                  3 size of the RAM chips, 2 wrap, 1 burst, 0 page mode
//   DE0043         Ramsey's version, 0F for the A4000's
//
// Bits 0 to 6 of Gary's three read as ones. Ramsey's bits are only kept: the fast RAM
// (a1230_card.sv) always has bursts, and its speed is its own.
//
// Kickstart asks for no bus errors while it looks for memory, and for bus errors after that.
// The registers and the times, 9 us and 250 ms, are those of Commodore's A3000+ specification.
module fat_gary #(
    parameter int PAL_HZ = 28_375_160, NTSC_HZ = 28_636_364     // clk, by ntsc
) (
    input  logic        clk, rst,
    input  logic        ntsc,
    // One access: sel with rd or wr for the length of the strobe. be and the data have the
    // byte of the lowest address on top, as on the processor's bus.
    input  logic        sel, wr,
    input  logic        version,          // address bit 6
    input  logic [3:0]  be,
    input  logic [31:0] wdata,
    output logic [31:0] rdata,
    input  logic        lost,             // a cycle that nobody answers, until it ends
    output logic        done, berr        // how it ends
);
    wire  [22:0] answer = ntsc ? 23'(NTSC_HZ / 111_111) : 23'(PAL_HZ / 111_111);
    wire  [22:0] fault  = ntsc ? 23'(NTSC_HZ / 4) : 23'(PAL_HZ / 4);

    logic        cold = 1'b1;
    logic        error, never;
    logic [7:0]  ramsey;
    logic [22:0] count;
    assign rdata = {error, 7'h7F, never, 7'h7F, cold, 7'h7F, version ? 8'h0F : ramsey};
    assign done = lost && !error && !never && count >= answer;
    assign berr = lost && error && !never && count >= fault;

    always_ff @(posedge clk) begin
        if (!lost) count <= '0; else if (!done && !berr) count <= count + 23'd1;
        if (sel && wr && !version) begin
            if (be[3]) error  <= wdata[31];
            if (be[2]) never  <= wdata[23];
            if (be[1]) cold   <= 1'b0;
            if (be[0]) ramsey <= wdata[7:0];
        end
        if (rst) begin {error, never} <= '0; ramsey <= 8'h08; end
    end
endmodule
