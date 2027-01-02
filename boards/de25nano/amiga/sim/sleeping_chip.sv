// SPDX-License-Identifier: GPL-3.0-or-later
// The clock for FES's model of the SDRAM chip, which doesn't know self refresh. A
// sleeping chip doesn't look at its clock, so the model gets none, whatever clk does
// then. This counts what the model can't see: a sleep that doesn't begin with a refresh,
// a command while the chip sleeps or too soon after that, and pins that move in a sleep.
// It starts when CKE has been high once: before the reset the pins can be anything.
module sleeping_chip #(
    parameter int CLK_PS = 34920, T_XSR_PS = 80000
) (
    input  logic        clk, cke,
    input  logic        cs_n,
    input  logic [2:0]  command,          // {RAS, CAS, WE}, active low
    output logic        chip_clk,
    output int          sleeps, faults
);
    logic asleep = 1'b0, low = 1'b0;      // low: CKE at the last edge, as it changes with the falling one
    logic began = 1'b0;
    int   since = 0;                      // clocks since the last sleep
    localparam int XSR = T_XSR_PS / CLK_PS;
    wire  nop = cs_n || command == 3'b111;
    initial {sleeps, faults} = '0;
    assign chip_clk = clk && !(asleep && !cke);
    always @(posedge clk) begin
        low <= !cke;
        if (cke) began <= 1'b1;
        if (asleep) since <= 0; else if (since <= XSR) since <= since + 1;
        if (began && !cke && !asleep) begin
            sleeps <= sleeps + 1;
            if (cs_n || command != 3'b001) faults <= faults + 1;
        end
        if (began && (asleep || since <= XSR && sleeps != 0) && !nop) faults <= faults + 1;
    end
    always @(negedge clk) asleep <= low;
endmodule
