// SPDX-License-Identifier: GPL-3.0-or-later
// a1200_sdram on FES's model of the chip, which checks every command against
// the data sheet's times, and the 68030 card's a1230_sdram beside it on the second chip. The clocks are the NTSC machine's, the faster ones.
module a1200_memory_top (
    input  logic        clk3, rst,
    output logic        clk,
    output logic [2:0]  phase,
    input  logic        park,
    output logic        ready, cleared, parked,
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
    input  logic        fast_read, fast_write,
    input  logic [25:2] fast_addr,
    input  logic [3:0]  fast_be,
    input  logic [31:0] fast_wdata,
    output logic        fast_hit, fast_taken,
    output logic [3:0]  fast_valid,
    output logic [31:0] fast_line [4],
    input  logic        survey,                    // when it changes, the second chip's halfwords that aren't zero are counted
    output int          used,
    output logic [31:0] violations [3], refreshes, fast_refreshes, collisions,
    output int          sleeps [2], sleep_faults [2]
);
    // The PLL: clk rises together with every third edge of clk3.
    logic [1:0] third = 2'd0;
    initial clk = 1'b0;
    always @(posedge clk3) begin
        third = third == 2'd2 ? 2'd0 : third + 2'd1;
        clk = third == 2'd0;
    end
    always_ff @(posedge clk) phase <= rst ? 3'd0 : phase + 3'd1;

    logic        closed, own_still, cke, ras_n, cas_n, we_n, dq_oe;
    logic [1:0]  cs_n, ba, dqm;
    logic [12:0] a;
    logic [15:0] dq_o, dq_i, chip_q [3];
    logic [4:0]  slot_step;
    logic        slot_first, slot_first_we, slot_second, slot_second_we, slot_command, holds_second, own_go, own_oe;
    logic [31:0] in_words;
    logic [2:0]  own_command;
    logic [1:0]  own_ba, own_dqm;
    logic [12:0] own_a;
    logic [15:0] own_dq;
    a1200_sdram #(.CARD(1'b1)) sdram (.*);
    a1230_sdram card (.start(ready), .still(closed), .stands(own_still), .*);

    // Two for the first chip, which differ in the order they want for the refreshes at power-up, and the second chip.
    logic [31:0] count [3];
    logic        drive [3];
    logic [1:0]  chip_clk;
    for (genvar i = 0; i < 2; i++) begin : sleep
        sleeping_chip #(.CLK_PS(11640)) sleeper (.clk(!clk3), .cke, .cs_n(cs_n[i]), .command({ras_n, cas_n, we_n}),
            .chip_clk(chip_clk[i]), .sleeps(sleeps[i]), .faults(sleep_faults[i]));
    end
    for (genvar i = 0; i < 3; i++) begin : chip
        fes_sdram_chip #(.CHIP(i), .CLK_PS(11640), .T_INIT_PS(100000000), .T_REFI_PS(7800000), .POSTPONE_MAX(1),
            .INIT_ORDER(i % 2), .EXPECT_EMRS(1)) model (.clk(chip_clk[i / 2]), .cke, .cs_n(cs_n[i / 2]), .ras_n, .cas_n, .we_n, .ba, .a,
            .dqm, .dq_in(dq_o), .dq_in_oe(dq_oe), .fault(4'd0), .dq_out(chip_q[i]), .drive(drive[i]),
            .violations(violations[i]), .refreshes(count[i]), .activates(), .columns());
    end
    // The way to the chip and back takes 11.6 ns here.
    always_ff @(negedge clk3) begin
        dq_i <= drive[2] ? chip_q[2] : chip_q[0];
        if (rst) collisions <= '0; else if (drive[0] && drive[2]) collisions <= collisions + 32'd1;
    end
    always @(survey) begin
        used = 0;
        for (int i = 0; i < 1 << 25; i++) if (chip[2].model.mem[i] != 0) used++;
    end
    assign refreshes = count[0];
    assign fast_refreshes = count[2];
endmodule
