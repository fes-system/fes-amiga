// SPDX-License-Identifier: GPL-3.0-or-later
// a1200_sdram on FES's model of the chip, which checks every command against
// the data sheet's times. The clocks are the NTSC machine's, the faster ones.
module a1200_memory_top (
    input  logic        clk3, rst,
    output logic        clk,
    output logic [2:0]  phase,
    output logic        ready,
    input  logic        ram_req, ram_we,
    input  logic [7:0]  ram_be,
    input  logic [24:2] ram_addr,
    input  logic [63:0] ram_wdata,
    output logic [63:0] ram_rdata,
    input  logic        cpu_req, cpu_we,
    input  logic [3:0]  cpu_be,
    input  logic [24:1] cpu_addr,
    input  logic [31:0] cpu_wdata,
    output logic [31:0] cpu_rdata,
    output logic        cpu_ack,
    input  logic        io_req,
    input  logic [1:0]  io_be,
    input  logic [24:0] io_addr,
    input  logic [15:0] io_wdata,
    output logic        io_ack,
    output logic [31:0] violations [2], refreshes
);
    // The PLL: clk rises together with every third edge of clk3.
    logic [1:0] third = 2'd0;
    initial clk = 1'b0;
    always @(posedge clk3) begin
        third = third == 2'd2 ? 2'd0 : third + 2'd1;
        clk = third == 2'd0;
    end
    always_ff @(posedge clk) phase <= rst ? 3'd0 : phase + 3'd1;

    logic        cs_n, ras_n, cas_n, we_n, dq_oe;
    logic [1:0]  ba, dqm;
    logic [12:0] a;
    logic [15:0] dq_o, dq_i, chip_q [2];
    a1200_sdram sdram (.*);

    // Two chips that differ in the order they want for the refreshes at power-up.
    logic [31:0] count [2];
    logic        drive [2];
    for (genvar i = 0; i < 2; i++) begin : chip
        fes_sdram_chip #(.CHIP(i), .CLK_PS(11640), .T_INIT_PS(100000000), .T_REFI_PS(7800000), .POSTPONE_MAX(1),
            .INIT_ORDER(i), .EXPECT_EMRS(1)) model (.clk(!clk3), .cke(1'b1), .cs_n, .ras_n, .cas_n, .we_n, .ba, .a,
            .dqm, .dq_in(dq_o), .dq_in_oe(dq_oe), .fault(4'd0), .dq_out(chip_q[i]), .drive(drive[i]),
            .violations(violations[i]), .refreshes(count[i]), .activates(), .columns());
    end
    // The way to the chip and back takes 11.6 ns here.
    always_ff @(negedge clk3) dq_i <= chip_q[0];
    assign refreshes = count[0];
endmodule
