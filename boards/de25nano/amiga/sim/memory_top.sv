// SPDX-License-Identifier: GPL-3.0-or-later
// amiga_store and amiga_sdram on FES's model of the chip, which checks every
// command against the data sheet's times. The clock is the NTSC machine's,
// the faster one.
module memory_top (
    input  logic        clk, rst,
    output logic [2:0]  phase,
    output logic        ready,
    input  logic        ram_req, ram_we,
    input  logic [1:0]  ram_be,
    input  logic [19:1] ram_addr,
    input  logic [15:0] ram_wdata,
    output logic [15:0] ram_rdata,
    input  logic        rom_req,
    input  logic [19:1] rom_addr,
    output logic [15:0] rom_rdata,
    input  logic [17:0] firmware_addr,
    input  logic [15:0] firmware_data,
    input  logic [1:0]  firmware_enable,
    output logic        firmware_ready,
    input  logic [19:0] media_addr,
    input  logic [15:0] media_data,
    input  logic [1:0]  media_enable,
    output logic        media_ready,
    input  logic        copy_req,
    input  logic [19:0] copy_addr,
    output logic        copy_ready,
    output logic [7:0]  copy_data,
    input  logic        drive_req, drive_we,
    input  logic [18:0] drive_addr,
    input  logic [15:0] drive_wdata,
    output logic        drive_ack,
    output logic [15:0] drive_rdata,
    output logic [31:0] violations [2], refreshes
);
    import amiga_board_pkg::*;
    always_ff @(posedge clk) phase <= rst ? 3'd0 : phase + 3'd1;

    logic        io_req, io_we, io_ack, cs_n, ras_n, cas_n, we_n, dq_oe;
    logic [1:0]  io_be, ba, dqm;
    logic [24:0] io_addr;
    logic [15:0] io_wdata, io_rdata, dq_o, dq_i, chip_q [2];
    logic [12:0] a;
    amiga_store store (.*, .req(io_req), .we(io_we), .be(io_be), .addr(io_addr), .wdata(io_wdata),
        .ack(io_ack), .rdata(io_rdata));
    amiga_sdram sdram (.*, .ram_addr(RAM_BASE + {6'd0, ram_addr}), .rom_addr(ROM_BASE + {6'd0, rom_addr}));

    // Two chips that differ in the order they want for the refreshes at power-up.
    logic [31:0] count [2];
    for (genvar i = 0; i < 2; i++) begin : chip
        fes_sdram_chip #(.CHIP(i), .CLK_PS(34920), .T_INIT_PS(100000000), .T_REFI_PS(7800000), .POSTPONE_MAX(1),
            .INIT_ORDER(i), .EXPECT_EMRS(1)) model (.clk(!clk), .cke(1'b1), .cs_n, .ras_n, .cas_n, .we_n, .ba, .a,
            .dqm, .dq_in(dq_o), .dq_in_oe(dq_oe), .fault(4'd0), .dq_out(chip_q[i]), .drive(),
            .violations(violations[i]), .refreshes(count[i]), .activates(), .columns());
    end
    assign dq_i = chip_q[0];
    assign refreshes = count[0];
endmodule
