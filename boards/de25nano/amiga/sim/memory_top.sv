// SPDX-License-Identifier: GPL-3.0-or-later
// amiga_firmware, amiga_memory_clear and amiga_sdram on FES's model of the chip, which checks every
// command against the data sheet's times. The clock is the NTSC machine's,
// the faster one.
module memory_top (
    input  logic        clk, rst,
    output logic [2:0]  phase,
    input  logic        park,
    output logic        ready, clearing, parked,
    input  logic        ram_req, ram_we,
    input  logic [1:0]  ram_be,
    input  logic [21:1] ram_addr,
    input  logic [15:0] ram_wdata,
    output logic [15:0] ram_rdata,
    input  logic        cpu_req, cpu_we,
    input  logic [1:0]  cpu_be,
    input  logic [24:0] cpu_addr,
    input  logic [15:0] cpu_wdata,
    output logic [15:0] cpu_rdata,
    input  logic [19:0] firmware_addr,
    input  logic [15:0] firmware_data,
    input  logic [1:0]  firmware_enable,
    output logic        firmware_ready,
    input  logic        survey,                    // when it changes, the halfwords of RAM that aren't zero are counted
    output int          used,
    input  logic [24:0] peek_addr,
    output logic [15:0] peek_data,
    output logic [31:0] violations [2], refreshes,
    output int          sleeps, sleep_faults
);
    import amiga_board_pkg::*;
    always_ff @(posedge clk) phase <= rst ? 3'd0 : phase + 3'd1;

    logic        io_req, io_ack, closed, cke, cs_n, ras_n, cas_n, we_n, dq_oe;
    logic [1:0]  io_be, ba, dqm;
    logic [24:0] io_addr;
    logic [15:0] io_wdata, dq_o, dq_i, chip_q [2];
    logic [12:0] a;
    amiga_firmware kickstart (.*, .req(io_req), .be(io_be), .addr(io_addr), .wdata(io_wdata), .ack(io_ack));
    logic [24:0] clear_addr;
    amiga_memory_clear #(.HALFWORDS(2)) clear (.clk, .rst(rst || !ready), .phase, .pause(closed), .busy(clearing), .addr(clear_addr));
    amiga_sdram sdram (.*, .ram_req(ram_req || clearing), .ram_we(ram_we || clearing), .ram_pair(clearing), .ram_be(ram_be | {2{clearing}}),
        .ram_addr(clearing ? clear_addr : RAM_BASE + {4'd0, ram_addr}), .ram_wdata(clearing ? '0 : ram_wdata));
    // The model's addresses are {bank, row, column}.
    assign peek_data = chip[0].model.mem[{peek_addr[11:10], peek_addr[24:12], peek_addr[9:0]}];

    logic        chip_clk;
    sleeping_chip sleeper (.clk(!clk), .cke, .cs_n, .command({ras_n, cas_n, we_n}), .chip_clk, .sleeps, .faults(sleep_faults));
    // Two chips that differ in the order they want for the refreshes at power-up.
    logic [31:0] count [2];
    for (genvar i = 0; i < 2; i++) begin : chip
        fes_sdram_chip #(.CHIP(i), .CLK_PS(34920), .T_INIT_PS(100000000), .T_REFI_PS(7800000), .POSTPONE_MAX(1),
            .INIT_ORDER(i), .EXPECT_EMRS(1)) model (.clk(chip_clk), .cke, .cs_n, .ras_n, .cas_n, .we_n, .ba, .a,
            .dqm, .dq_in(dq_o), .dq_in_oe(dq_oe), .fault(4'd0), .dq_out(chip_q[i]), .drive(),
            .violations(violations[i]), .refreshes(count[i]), .activates(), .columns());
    end
    always @(survey) begin
        used = 0;
        for (int i = 0; i < 1 << 25; i++) begin
            automatic logic [24:0] at = {i[22:10], i[24:23], i[9:0]};
            if (chip[0].model.mem[i] != 0 && (at - RAM_BASE < RAM_SIZE || at - FAST_BASE < FAST_SIZE))
                used++;
        end
    end
    assign dq_i = chip_q[0];
    assign refreshes = count[0];
endmodule
