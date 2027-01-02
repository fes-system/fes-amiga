// SPDX-License-Identifier: GPL-3.0-or-later
// Simulation top: the A1200 with the FES 68EC020 and memories that follow the
// machine's memory contract to the clock. Read data is garbage until the clock in
// which the contract says it is valid.
// A1200_CARD puts the 68030 card (a1230_card.sv) in the 68EC020's place, and with FAST_CARD, too, the A4000's
// fast processor card (fast_card.sv).
module a1200_sim_top
    import amiga_pkg::*;
#(
    parameter bit FPU = 1'b0,             // on the 68030 card
    parameter bit A4000 = 1'b0,           // with the 68030 card
    parameter bit CD32 = 1'b0,            // with the extension ROM in the upper half of rom
    parameter bit EXT_ROM = 1'b0          // the same ROM on an A4000 with the fast card, for AROS
) (
    input  logic        clk, rst, ntsc,
`ifdef A1200_CARD
    input  logic        clk3, cpu_clk,           // three times and twice clk, or six times for the fast card; they rise together
    output logic [31:0] violations [2],
    output logic [31:0] c_addr, c_din, c_dout,   // the 68030's own bus
    output logic [2:0]  c_fc,
    output logic        c_as_n, c_rw,
`endif
    input  logic        fast_ram,                // 4 MiB in the trapdoor
    output logic [2:0]  phase,
    // DF0: a bench memory.
    input  logic        fd_disk_in, fd_protect, fd_raw,
    output logic        fd_req, fd_we,
    output logic [20:0] fd_addr,
    output logic [15:0] fd_wdata,
    input  logic        fd_ack,
    input  logic [15:0] fd_rdata,
    // The hard disk: a bench memory too.
    input  logic        hd_present,
    input  logic [31:0] hd_sectors,
    output logic        hd_req, hd_we,
    output logic [27:0] hd_lba,
    input  logic        hd_done, hd_buf_we,
    input  logic [7:0]  hd_buf_addr,
    input  logic [15:0] hd_buf_wdata,
    output logic [15:0] hd_buf_rdata,
    output logic [23:0] rgb,
    output logic        hsync_n, vsync_n, hblank, vblank,
    output logic [9:0]  video_x,
    output logic [10:0] video_y,
    output logic signed [15:0] audio_l, audio_r,
    output logic        power_led,
    input  logic        key_valid, key_up,
    input  logic [6:0]  key_code,
    output logic        key_ready,
    input  logic [3:0]  joy0_n, joy1_n,
    input  logic [1:0]  fire0_n, fire1_n,
    output logic        ser_txd,
    // The CD32's disc, save memory and pads: a bench's too.
    input  logic        cd_disc,
    input  logic [6:0]  cd_first, cd_last,
    output logic [6:0]  cd_toc_track,
    input  logic [23:0] cd_toc_data,
    output logic        cd_read_start, cd_read_stop,
    output logic [19:0] cd_read_from,
    input  logic        cd_word_valid,
    input  logic [31:0] cd_word,
    output logic        cd_word_take,
    input  logic        cd_read_error,
    output logic        cd_led,
    input  logic        nv_we,
    input  logic [9:0]  nv_addr,
    input  logic [7:0]  nv_wdata,
    output logic [7:0]  nv_rdata,
    output logic        nv_idle, nv_changed,
    input  logic [1:0]  pad_fitted,
    input  logic [6:0]  pad0, pad1,
    // For tests: the processor's bus and Alice's slots.
    output logic [23:0] o_addr,
    output logic        o_as_n, o_rw, o_halted,
    output logic [31:0] o_din, o_dout,
    output logic [3:0]  dbg_owner,
    output logic [7:0]  dbg_hpos,
    output logic [7:0]  dbg_rga,
    output logic        dbg_rga_we,
    output logic [15:0] dbg_cdb
);
    logic        beyond, clk_en_p, clk_en_n, reset_in_n, reset_out, as_n, rw, berr_n, avec_n;
    logic [31:0] addr;
    logic [2:0]  fc, ipl_n;
    logic [1:0]  siz, dsack_n;
    logic [31:0] din, dout;

    logic        ram_req, ram_we, rom_req, rom_valid;
    logic [7:0]  ram_be;
    logic [20:3] ram_addr;
    logic [19:2] rom_addr;
`ifndef A1200_CARD
    logic [63:0] ram [1 << 18] /* verilator public_flat_rw */;
    logic [31:0] rom [1 << 18] /* verilator public_flat_rw */;
    logic [31:0] fast [1 << 20] /* verilator public_flat_rw */;

    wire         held = rst;
    logic [63:0] ram_wdata, ram_rdata, ram_q;
    logic [31:0] rom_rdata, rom_q;
    logic [15:0] noise;
    logic [2:0]  ram_wait, rom_wait;
    always_ff @(posedge clk) begin
        noise <= {noise[14:0], !(noise[15] ^ noise[13] ^ noise[12] ^ noise[10])};
        if (ram_req) begin
            if (ram_we) for (int i = 0; i < 8; i++) if (ram_be[i]) ram[ram_addr][8*i +: 8] <= ram_wdata[8*i +: 8];
            ram_q <= ram[ram_addr]; ram_wait <= 3'd3;
        end else if (ram_wait != 0) ram_wait <= ram_wait - 3'd1;
        if (rom_req) begin rom_q <= rom[rom_addr]; rom_wait <= 3'd3; end
        else if (rom_wait != 0) rom_wait <= rom_wait - 3'd1;
    end
    // Requested in phase 1, valid from phase 5: four clocks later.
    assign ram_rdata = ram_wait == 0 ? ram_q : {4{noise}};
    assign rom_rdata = rom_wait == 0 ? rom_q : {2{noise}};
    assign rom_valid = rom_wait == 0;

    // Fast RAM, which answers after a few clocks.
    logic        exp_sel, exp_ready, fast_req, fast_we, fast_ack;
    logic [3:0]  fast_be;
    logic [22:2] fast_addr;
    logic [31:0] exp_rdata, fast_wdata, fast_q;
    logic [2:0]  fast_wait;
    a1200_fast_ram trapdoor (.clk, .rst(rst || !reset_in_n || reset_out), .size(fast_ram ? 2'd2 : 2'd0), .cpu_addr(addr[23:0]),
        .cpu_as_n(as_n), .cpu_rw(rw), .cpu_siz(siz), .cpu_dout(dout), .exp_sel, .exp_ready, .exp_rdata,
        .req(fast_req), .we(fast_we), .be(fast_be), .addr(fast_addr), .wdata(fast_wdata), .ack(fast_ack), .rdata(fast_q));
    always_ff @(posedge clk) begin
        fast_ack <= fast_wait == 3'd4;
        fast_wait <= fast_req && !fast_ack && fast_wait != 3'd4 ? fast_wait + 3'd1 : 3'd0;
        if (fast_wait == 3'd4) begin
            if (!fast_we) fast_q <= fast[fast_addr[21:2]];
            else for (int i = 0; i < 4; i++) if (fast_be[i]) fast[fast_addr[21:2]][8*i +: 8] <= fast_wdata[8*i +: 8];
        end
    end
`else
    // With the 68030 card everything is in the DE25-Nano's two SDRAM chips, behind its controllers.
    logic        ready, held, rom_wait, exp_sel, exp_ready;
    logic [63:0] ram_wdata, ram_rdata;
    logic [31:0] rom_rdata, exp_rdata;
    assign held = rst || !ready;
    assign {exp_sel, exp_ready, exp_rdata} = {1'b0, 1'b1, 32'hFFFF_FFFF};
    always_ff @(posedge clk) if (held || rom_valid) rom_wait <= 1'b0; else if (rom_req) rom_wait <= 1'b1;
    logic        memory_ack;
    assign rom_valid = rom_wait && memory_ack;

    logic        fast_read, fast_write, fast_hit, fast_taken, holds_second, own_go, own_oe;
    logic [25:2] fast_addr;
    logic [3:0]  fast_be, fast_valid;
    logic [31:0] fast_wdata, fast_line [4], in_words;
    logic [4:0]  slot_step;
    logic        slot_first, slot_first_we, slot_second, slot_second_we, slot_command;
    logic [2:0]  own_command;
    logic [1:0]  own_ba, own_dqm;
    logic [12:0] own_a;
    logic [15:0] own_dq;
    logic [1:0]  cs_n, ba, dqm;
    logic        ras_n, cas_n, we_n, dq_oe;
    logic [12:0] a;
    logic [15:0] dq_o, dq_i, chip_q [2];
    logic        drive [2], closed, own_still;
    a1200_sdram memory (.clk, .clk3, .rst, .phase, .ready, .ram_req, .ram_we, .ram_be, .ram_addr(23'(ram_addr)), .ram_wdata, .ram_rdata,
        .cpu_req(rom_wait), .cpu_we(1'b0), .cpu_be(4'hF), .cpu_addr(24'h0C0000 + 24'(rom_addr)), .cpu_wdata('0), .cpu_rdata(rom_rdata),
        .cpu_ack(memory_ack), .io_req(1'b0), .io_be('0), .io_addr('0), .io_wdata('0), .io_ack(), .park(1'b0), .parked(), .cke(), .*);
`ifdef FAST_CARD
    logic         mem_read, mem_write, mem_wrote, cleared;
    logic [25:5]  mem_addr;
    logic [1:0]   mem_first;
    logic [255:0] mem_wdata;
    logic [3:0]   mem_got;
    logic [63:0]  mem_rdata [4];
    fast_card_sdram #(.CLEAR(1'b0)) fast_memory (.start(ready), .still(closed), .stands(own_still), .*);
`else
    a1230_sdram #(.CLEAR(1'b0)) fast_memory (.start(ready), .cleared(), .still(closed), .stands(own_still), .*);
`endif
    for (genvar i = 0; i < 2; i++) begin : chip
        fes_sdram_chip #(.CHIP(i), .CLK_PS(11636), .T_INIT_PS(100000000), .T_REFI_PS(7800000), .POSTPONE_MAX(1), .EXPECT_EMRS(1)) model (
            .clk(!clk3), .cke(1'b1), .cs_n(cs_n[i]), .ras_n, .cas_n, .we_n, .ba, .a, .dqm, .dq_in(dq_o), .dq_in_oe(dq_oe),
            .fault(4'd0), .dq_out(chip_q[i]), .drive(drive[i]), .violations(violations[i]), .refreshes(), .activates(), .columns());
    end
    always_ff @(negedge clk3) begin
        dq_i <= drive[1] ? chip_q[1] : chip_q[0];
        if (drive[0] && drive[1]) $display("both SDRAM chips drive the data lines");
    end
`endif

    logic        ide_rd, ide_wr, ide_irq;
    logic [1:0]  ide_cs_n;
    logic [2:0]  ide_addr;
    logic [15:0] ide_wdata, ide_rdata;
    ata_drive drive_i (.clk, .rst(held || !reset_in_n || reset_out), .ide_cs_n, .ide_addr, .ide_rd, .ide_wr, .ide_wdata, .ide_rdata,
        .ide_irq, .led(), .present(hd_present), .sectors(hd_sectors), .cylinders(hd_sectors[24:9]), .heads(5'd16), .spt(6'd32),
        .disk_req(hd_req), .disk_we(hd_we), .disk_lba(hd_lba), .disk_done(hd_done), .disk_error(1'b0), .buf_addr(hd_buf_addr),
        .buf_we(hd_buf_we), .buf_wdata(hd_buf_wdata), .buf_rdata(hd_buf_rdata), .frozen(1'b0), .fenced());

    logic [7:0] pots [4];
    always_comb for (int i = 0; i < 4; i++) pots[i] = 8'hFF;
    logic [20:0] fda [1];
    logic [15:0] fdw [1];
    assign fd_addr = fda[0]; assign fd_wdata = fdw[0];
    a1200_machine #(.CD32(CD32), .A4000(A4000)) machine (.clk, .rst(held), .ntsc, .ext_rom(CD32 || EXT_ROM), .phase, .cpu_clk_en_p(clk_en_p), .cpu_clk_en_n(clk_en_n),
        .cpu_reset_in_n(reset_in_n), .cpu_reset_out(reset_out), .cpu_addr(addr[23:0]), .cpu_beyond(beyond), .cpu_as_n(as_n), .cpu_rw(rw), .cpu_fc(fc),
        .cpu_siz(siz), .cpu_dout(dout), .cpu_din(din), .cpu_dsack_n(dsack_n), .cpu_berr_n(berr_n), .cpu_avec_n(avec_n),
        .cpu_ipl_n(ipl_n), .ram_req, .ram_we, .ram_be, .ram_addr, .ram_wdata, .ram_rdata, .rom_req, .rom_addr, .rom_valid, .rom_rdata,
        .exp_sel, .exp_ready, .exp_rdata, .exp_int2_n(1'b1), .exp_int6_n(1'b1),
        .ide_cs_n, .ide_addr, .ide_rd, .ide_wr, .ide_wdata, .ide_rdata, .ide_wait(1'b0), .ide_irq,
        .fd_connected(!CD32 || fd_disk_in), .fd_disk_in, .fd_protect, .fd_raw, .fd_req, .fd_we, .fd_addr(fda), .fd_wdata(fdw), .fd_ack, .fd_rdata, .fd_writing(), .fd_led(),
        .rgb, .hsync_n, .vsync_n, .csync_n(), .hblank, .vblank, .long_field(), .video_x, .video_y, .audio_l, .audio_r, .power_led,
        .key_valid, .key_code, .key_up, .key_ready, .caps_led(), .joy0_n, .joy1_n, .fire0_n, .fire1_n, .mid_n(2'b11), .pot_pos(pots),
        .cd_disc, .cd_first, .cd_last, .cd_toc_track, .cd_toc_data, .cd_read_start, .cd_read_stop, .cd_read_from, .cd_word_valid, .cd_word,
        .cd_word_take, .cd_read_error, .cd_led, .nv_we, .nv_addr, .nv_wdata, .nv_rdata, .nv_idle, .nv_changed, .pad_fitted, .pad0, .pad1,
        .ser_rxd(1'b1), .ser_dsr_n(1'b1), .ser_cts_n(1'b1), .ser_cd_n(1'b1), .ser_txd, .ser_rts_n(), .ser_dtr_n(), .par_i(8'hFF),
        .par_o(), .par_oe(), .par_strobe_n(), .par_ack_n(1'b1), .par_busy(1'b1), .par_pout(1'b1), .par_sel(1'b1),
        .par_busy_o(), .par_pout_o(), .par_sel_o(), .dbg_owner, .dbg_hpos, .dbg_rga, .dbg_rga_we, .dbg_cdb);

`ifndef A1200_CARD
    assign beyond = 1'b0;
    m68020 cpu (.clk, .rst, .clk_en_p, .clk_en_n, .addr, .fc, .siz, .as_n, .ds_n(), .rw, .rmc_n(), .data_in(din), .data_out(dout),
        .data_oe(), .dsack_n, .berr_n, .avec_n, .ipl_n, .br_n(1'b1), .bg_n(), .bus_oe(), .cdis_n(1'b1), .reset_in_n,
        .halt_in_n(reset_in_n), .reset_out, .halt_out(o_halted));
`else
    assign addr[31:24] = '0;
`ifdef FAST_CARD
    fast_card #(.EXT_ROM(EXT_ROM)) card (.clk, .fast_clk(cpu_clk), .rst(held), .memory_ready(cleared), .phase0(phase[0]), .board_reset_in_n(reset_in_n), .board_reset_out(reset_out),
        .board_addr(addr[23:0]), .board_beyond(beyond), .board_as_n(as_n), .board_rw(rw), .board_fc(fc), .board_siz(siz), .board_dout(dout), .board_din(din),
        .board_dsack_n(dsack_n), .board_berr_n(berr_n), .board_ipl_n(ipl_n), .halted(o_halted), .gfx_req(), .gfx_we(), .gfx_addr(), .gfx_size(), .gfx_wdata(), .gfx_ack(1'b0), .gfx_rdata('0), .*);
    assign {c_addr, c_as_n, c_rw, c_din, c_dout, c_fc} = {7'd0, beyond, addr[23:0], as_n, rw, din, dout, fc};
`else
    a1230_card #(.FPU(FPU), .A4000(A4000)) card (.clk, .cpu_clk, .rst(held), .phase0(phase[0]), .board_reset_in_n(reset_in_n), .board_reset_out(reset_out),
        .board_addr(addr[23:0]), .board_beyond(beyond), .board_as_n(as_n), .board_rw(rw), .board_fc(fc), .board_siz(siz), .board_dout(dout), .board_din(din),
        .board_dsack_n(dsack_n), .board_berr_n(berr_n), .board_ipl_n(ipl_n), .halted(o_halted), .*);
    assign {c_addr, c_as_n, c_rw, c_din, c_dout, c_fc} = {card.a, card.as_n, card.a_rw, card.din, card.wdata, card.a_fc};
`endif
`endif
    assign {o_addr, o_as_n, o_rw, o_din, o_dout} = {addr[23:0], as_n, rw, din, dout};
endmodule
