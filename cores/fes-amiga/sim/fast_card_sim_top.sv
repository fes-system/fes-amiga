// SPDX-License-Identifier: GPL-3.0-or-later
// Simulation top: the A4000's fast processor card and its SDRAM on the DE25-Nano, with a bench (fast_card_tb.cpp) for the
// board, and other traffic on the first SDRAM chip.
module fast_card_sim_top (
    input  logic        clk, clk3, fast_clk, rst,
    input  logic        phase0,
    input  logic [2:0]  phase,
    input  logic        ram_req, ram_we, cpu_req,
    input  logic [7:0]  ram_be,
    output logic        memory_ready, halted,
    output logic [31:0] violations [2],
    output logic        both,
    input  logic        reset_n,
    output logic        reset_out,
    output logic [23:0] addr,
    output logic        beyond, as_n, rw,
    output logic [1:0]  siz,
    output logic [31:0] dout,
    input  logic [31:0] din,
    input  logic [1:0]  dsack_n,
    input  logic        berr_n,
    input  logic [2:0]  ipl_n
);
    logic         ready, mem_read, mem_write, mem_wrote, holds_second, own_go, own_oe, slot_first, slot_first_we, slot_second, slot_second_we, slot_command;
    logic [25:5]  mem_addr;
    logic [1:0]   mem_first, own_ba, own_dqm, cs_n, ba, dqm;
    logic [255:0] mem_wdata;
    logic [3:0]   mem_got;
    logic [63:0]  mem_rdata [4];
    logic [31:0]  in_words;
    logic [4:0]   slot_step;
    logic [2:0]   own_command;
    logic [12:0]  own_a, a;
    logic [15:0]  own_dq, dq_o, dq_i, chip_q [2];
    logic         ras_n, cas_n, we_n, dq_oe, drive [2], closed, own_still;
    a1200_sdram memory (.clk, .clk3, .rst, .phase, .ready, .ram_req, .ram_we, .ram_be, .ram_addr('0), .ram_wdata('1), .ram_rdata(),
        .cpu_req, .cpu_we(ram_be[0]), .cpu_be(ram_be[4:1]), .cpu_addr('0), .cpu_wdata('0), .cpu_rdata(),
        .cpu_ack(), .io_req(1'b0), .io_be('0), .io_addr('0), .io_wdata('0), .io_ack(), .park(1'b0), .parked(), .cke(), .*);
    fast_card_sdram #(.CLEAR(1'b0)) fast_memory (.start(ready), .cleared(memory_ready), .still(closed), .stands(own_still), .*);
    fast_card card (.clk, .fast_clk, .rst(rst || !memory_ready), .memory_ready, .phase0, .board_reset_in_n(reset_n), .board_reset_out(reset_out), .board_addr(addr),
        .board_beyond(beyond), .board_as_n(as_n), .board_rw(rw), .board_fc(), .board_siz(siz), .board_dout(dout), .board_din(din), .board_dsack_n(dsack_n),
        .board_berr_n(berr_n), .board_ipl_n(ipl_n), .halted, .gfx_req(), .gfx_we(), .gfx_addr(), .gfx_size(), .gfx_wdata(), .gfx_ack(1'b0), .gfx_rdata('0), 
        .*);
    for (genvar i = 0; i < 2; i++) begin : chip
        fes_sdram_chip #(.CHIP(i), .CLK_PS(11636), .T_INIT_PS(100000000), .T_REFI_PS(7800000), .POSTPONE_MAX(1), .EXPECT_EMRS(1)) model (
            .clk(!clk3), .cke(1'b1), .cs_n(cs_n[i]), .ras_n, .cas_n, .we_n, .ba, .a, .dqm, .dq_in(dq_o), .dq_in_oe(dq_oe),
            .fault(4'd0), .dq_out(chip_q[i]), .drive(drive[i]), .violations(violations[i]), .refreshes(), .activates(), .columns());
    end
    initial both = 1'b0;
    always_ff @(negedge clk3) begin
        dq_i <= drive[1] ? chip_q[1] : chip_q[0];
        if ((drive[0] && drive[1]) || (dq_oe && (drive[0] || drive[1]))) begin
            both <= 1'b1;
            $display("two drive the data lines: chips %b%b, FPGA %b, step %0d, first %b%b second %b%b", drive[1], drive[0], dq_oe, slot_step, slot_first, slot_first_we, slot_second, slot_second_we);
        end
    end
endmodule
