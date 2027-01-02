// SPDX-License-Identifier: GPL-3.0-or-later
// The board wrapper with FES's model of the SDRAM chip on its pins, which
// checks every command against the data sheet's times. Beside the host's buses
// the bench sees the chip's contents, and the machine's own picture to compare
// the host's with.
module board_top
    import amiga_board_pkg::*;
(
    input  logic         clk_sys, machine_clk, pixel_clk, reset_n,
    // What the PLL is set to: the machine clock's period, 0 while the PLL has no lock, and the faster clocks' ratios to it.
    output int           pll_fs, pll_mem, pll_cpu,
    output logic         pll_broken,               // a rule of its reconfiguration
    output logic         ntsc,                     // what the machine is, once settled
    output int           sleeps, sleep_faults,     // the SDRAM's
    input  logic         mem_clk,                  // the A1200's: three times machine_clk
    input  logic         cpu_clk,                  // the processor card's: twice machine_clk, or six times
    // The two register blocks on the host's bus.
    input  logic [4:0]   computer_address,
    input  logic         computer_read, computer_write,
    input  logic [31:0]  computer_writedata,
    output logic [31:0]  computer_readdata,
    output logic         computer_readdatavalid, computer_writeresponsevalid, computer_waitrequest,
    output logic [1:0]   computer_response,
    input  logic [5:0]   window_address,
    input  logic         window_read, window_write,
    input  logic [31:0]  window_writedata,
    output logic [31:0]  window_readdata,
    output logic         window_readdatavalid, window_writeresponsevalid, window_waitrequest,
    output logic [1:0]   window_response,
    // The master in the host's memory.
    output logic [31:0]  win_address,
    output logic [7:0]   win_burstcount,
    output logic         win_read, win_write,
    output logic [127:0] win_writedata,
    output logic [15:0]  win_byteenable,
    input  logic         win_waitrequest, win_readdatavalid, win_writeresponsevalid,
    input  logic [127:0] win_readdata,
    output logic signed [15:0] audio_left, audio_right,
    output logic         exec_reset, video_vs,

    output logic         pixel, half,              // rgb belongs to (x, y) now; half: it is the pixel's second clock
    output logic [23:0]  rgb,
    output logic [9:0]   video_x,
    output logic [10:0]  video_y,
    input  logic [24:0]  peek_address,             // halfwords, as amiga_board_pkg counts them
    output logic [15:0]  peek_data,
    input  logic         survey,                   // when it changes, the halfwords of RAM that aren't zero are counted
    output int           used,
    output logic [31:0]  violations
);
    // The chips' times, in clocks of the NTSC machine, the faster one.
`ifdef FES_AMIGA_1200
    localparam int CLK_PS = 11636;
`else
    localparam int CLK_PS = 34920;
`endif
    logic         dram_clk, dram_cke, dram_ras_n, dram_cas_n, dram_we_n, dram_dq_oe;
    logic [12:0]  dram_addr;
    logic [1:0]   dram_ba, dram_cs_n, dram_dqm;
    logic [15:0]  dram_dq_i, dram_dq_o, chip_q;
    logic [31:0]  broken [2];
    // The machine's PLL, as the fit leaves it: at the NTSC machine's clocks. The model starts with other dividers,
    // which count from the first retune.
    logic        pll_locked, pll_read, pll_write, pll_open;
    logic [8:0]  pll_address;
    logic [7:0]  pll_writedata, pll_readdata;
    logic [31:0] pll_mn, pll_c0, pll_c2, pll_c3;
    logic [15:0] retunes;
    fes_sim_hvio_iopll #(.ALLOW_FULL_RECONFIG(1'b1), .RELOCK_CYCLES(200), .READY_CYCLES(300)) pll (
        .core_avl_clk(clk_sys), .rst_n(reset_n), .locked(reset_n), .core_avl_address(pll_address), .core_avl_read(pll_read),
        .core_avl_write(pll_write), .core_avl_writedata(pll_writedata), .core_avl_readdata(pll_readdata), .rw_enabled(pll_open),
        .cur_phase_mux(), .cur_counter_preset(), .cur_shadow(pll_c3), .write_count(), .protocol_error(pll_broken), .last_error_code(),
        .sim_locked(pll_locked), .cur_mn_reg(pll_mn), .cur_charge_reg(), .cur_c0_reg(pll_c0), .cur_c1_reg(), .cur_c2_reg(pll_c2),
        .recal_en_reg(), .cal_stat_reg(), .pll_rst_reg(), .cal_req_reg(), .reset_count(), .recal_count(retunes));
    function automatic int total(input logic [31:0] divider);        // high + low
        return divider[8] ? 1 : int'(divider[30:23]) + int'(divider[7:0]);
    endfunction
    wire signed [31:0] pll_n = pll_mn[8] ? 1 : int'(pll_mn[7:0]) + int'(pll_mn[16:9]);
    always_comb begin
`ifdef FES_AMIGA_1200
        pll_fs = 34909091;
`else
        pll_fs = 34920635;
`endif
        pll_mem = 3;
        pll_cpu = `ifdef FES_AMIGA_4000_FAST 6 `else 2 `endif;
        if (retunes != 0) begin                                      // of 50 MHz
            pll_fs = int'(64'd20_000_000 * pll_n * total(pll_c0) / 64'(pll_mn[28:20]));
`ifdef FES_AMIGA_1200
            pll_mem = total(pll_c0) / total(pll_c2);
`endif
`ifdef FES_AMIGA_1200_030
            pll_cpu = total(pll_c0) / total(pll_c3);
`endif
        end
        if (!pll_locked) pll_fs = 0;
    end
    assign ntsc = board.ntsc;

    // The scanout's side of the host stays idle, and HDMI is ready.
    fes_de25_amiga_standard #(.BUILD_ID(128'h00112233_44556677_8899aabb_ccddeeff), .PLL_RETRY(100), .PLL_REST(100)) board (
        .clk_sys, .machine_clk, .pixel_clk,
        .pll_locked, .pll_address, .pll_read, .pll_write, .pll_writedata, .pll_readdata,
`ifdef FES_AMIGA_1200
        .sdram_mem_clk(mem_clk),
`endif
`ifdef FES_AMIGA_1200_030
        .sdram_cpu_clk(cpu_clk),
`endif
        .reset_n, .scanout_reset_n(reset_n), .pixel_reset_n(reset_n),
        .machine_reset_n(reset_n), .video_ready(1'b1), .stream_ready(1'b1), .clock_fault(1'b0),
        .computer_address, .computer_read, .computer_write, .computer_byteenable(4'hF), .computer_writedata,
        .computer_readdata, .computer_readdatavalid, .computer_writeresponsevalid, .computer_waitrequest,
        .computer_response,
        .scanout_address('0), .scanout_read(1'b0), .scanout_write(1'b0), .scanout_byteenable('0),
        .scanout_writedata('0), .scanout_readdata(), .scanout_readdatavalid(), .scanout_writeresponsevalid(),
        .scanout_waitrequest(), .scanout_response(), .avm_address(), .avm_burstcount(), .avm_read(),
        .avm_byteenable(), .avm_waitrequest(1'b0), .avm_readdata('0), .avm_readdatavalid(1'b0), .avm_response('0),
        .window_address, .window_read, .window_write, .window_byteenable(4'hF), .window_writedata,
        .window_readdata, .window_readdatavalid, .window_writeresponsevalid, .window_waitrequest, .window_response,
        .win_address, .win_burstcount, .win_read, .win_write, .win_writedata, .win_byteenable, .win_waitrequest,
        .win_readdata, .win_readdatavalid, .win_writeresponsevalid, .win_response('0),
        .video(), .video_rgb(), .video_de(), .video_hs(), .video_vs, .audio_left, .audio_right, .exec_reset,
        .dram_clk, .dram_cke, .dram_addr, .dram_ba, .dram_cs_n, .dram_dqm, .dram_ras_n, .dram_cas_n, .dram_we_n,
        .dram_dq_i, .dram_dq_o, .dram_dq_oe, .ui_active(), .display_faulted(), .display_quiesced());

    logic [1:0]  chip_clk;
    int          slept [2], unslept [2];
    for (genvar i = 0; i < 2; i++) begin : sleep
        sleeping_chip #(.CLK_PS(CLK_PS)) sleeper (.clk(dram_clk), .cke(dram_cke), .cs_n(dram_cs_n[i]),
            .command({dram_ras_n, dram_cas_n, dram_we_n}), .chip_clk(chip_clk[i]), .sleeps(slept[i]), .faults(unslept[i]));
    end
    assign sleeps = slept[0];
`ifdef FES_AMIGA_1200_030
    assign sleep_faults = unslept[0] + unslept[1];
`else
    assign sleep_faults = unslept[0];
`endif
    fes_sdram_chip #(.CLK_PS(CLK_PS), .T_INIT_PS(100000000), .T_REFI_PS(7800000), .POSTPONE_MAX(1), .EXPECT_EMRS(1)) chip (
        .clk(chip_clk[0]), .cke(dram_cke), .cs_n(dram_cs_n[0]), .ras_n(dram_ras_n), .cas_n(dram_cas_n), .we_n(dram_we_n),
        .ba(dram_ba), .a(dram_addr), .dqm(dram_dqm), .dq_in(dram_dq_o), .dq_in_oe(dram_dq_oe), .fault(4'd0),
        .dq_out(chip_q), .drive(), .violations(broken[0]), .refreshes(), .activates(), .columns());
    assign violations = broken[0] + broken[1];
`ifdef FES_AMIGA_1200_030
    // The second chip, for the card's fast RAM.
    logic [15:0]  second_q;
    logic         second_drives;
    fes_sdram_chip #(.CHIP(1), .CLK_PS(CLK_PS), .T_INIT_PS(100000000), .T_REFI_PS(7800000), .POSTPONE_MAX(1), .EXPECT_EMRS(1)) second (
        .clk(chip_clk[1]), .cke(dram_cke), .cs_n(dram_cs_n[1]), .ras_n(dram_ras_n), .cas_n(dram_cas_n), .we_n(dram_we_n),
        .ba(dram_ba), .a(dram_addr), .dqm(dram_dqm), .dq_in(dram_dq_o), .dq_in_oe(dram_dq_oe), .fault(4'd0),
        .dq_out(second_q), .drive(second_drives), .violations(broken[1]), .refreshes(), .activates(), .columns());
`else
    wire [15:0]   second_q = '0;
    wire          second_drives = 1'b0;
    assign broken[1] = {32{!dram_cs_n[1]}};        // nothing may select it
`endif
`ifdef FES_AMIGA_1200
    // The way to the chip and back, which is more than half of this clock.
    always_ff @(posedge dram_clk) dram_dq_i <= second_drives ? second_q : chip_q;
`else
    assign dram_dq_i = chip_q;
`endif
    // The controller's addresses are {row, bank, column}, the model's {bank, row, column}.
    assign peek_data = chip.mem[{peek_address[11:10], peek_address[24:12], peek_address[9:0]}];

    always @(survey) begin
        used = 0;
        for (int i = 0; i < 1 << 25; i++) begin
            automatic logic [24:0] at = {i[22:10], i[24:23], i[9:0]};
            if (chip.mem[i] != 0 && (at - RAM_BASE < RAM_SIZE || at - FAST_BASE < FAST_SIZE))
                used++;
`ifdef FES_AMIGA_1200_030
            if (second.mem[i] != 0) used++;
`endif
        end
    end

    assign pixel   = !board.core.machine_held;
    assign half    = !board.core.phase[0];
    assign rgb     = board.core.rgb;
    assign video_x = board.core.video_x;
    assign video_y = board.core.video_y;
endmodule
