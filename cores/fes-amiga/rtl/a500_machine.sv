// SPDX-License-Identifier: GPL-3.0-or-later
// The A500, A500+ or A600 without its processor. The 68000 sits on the other side of a
// standard asynchronous bus, so another CPU can take its place.
//
// One clock, four times the CPU clock and eight times the colour clock:
// 28.37516 MHz PAL, 28.63636 MHz NTSC. phase counts its eight clocks per
// colour clock. The CPU clock rises entering phases 0 and 4.
module a500_machine
    import amiga_pkg::*;
#(
    parameter int DRIVES = 1              // 1 to 4; DF0 is the internal drive
) (
    input  logic        clk, rst,         // rst: power-on or host reset
    input  logic        ntsc,
    // What is fitted, constant while the machine runs. An ECS Agnus with an OCS
    // Denise is a late A500, two ECS chips are an A500+ or an A600.
    input  chipset_t    agnus_type, denise_type,
    input  logic [20:19] chip_mask,       // chip RAM: 00 512 KiB, 01 1 MiB, 11 2 MiB
    input  logic        slow_ram,         // 512 KiB trapdoor RAM at C00000
    input  logic        gayle_fitted,     // Gayle instead of Gary: an A600
    input  logic        ext_rom,          // 512 KiB extension ROM at E00000
    output logic [2:0]  phase,

    // 68000 bus. Inputs from the CPU are registered on clk.
    output logic        cpu_clk_en_p, cpu_clk_en_n,
    output logic        cpu_reset_in_n, cpu_halt_in_n,
    input  logic        cpu_reset_out,    // the RESET instruction, active high
    input  logic [23:1] cpu_addr,
    input  logic        cpu_as_n, cpu_uds_n, cpu_lds_n, cpu_rw,
    input  logic [2:0]  cpu_fc,
    input  logic [15:0] cpu_dout,
    output logic [15:0] cpu_din,
    output logic        cpu_dtack_n, cpu_berr_n, cpu_vpa_n,
    input  logic        cpu_vma_n, cpu_e,
    output logic [2:0]  cpu_ipl_n,

    // Chip and slow RAM: up to 2 MiB and 512 KiB, bit 21 selects slow RAM. A request lasts one
    // clock, in phase 1. The clock edges that end phases 5, 6 and 7 use the data
    // of a read.
    output logic        ram_req, ram_we,
    output logic [1:0]  ram_be,
    output logic [21:1] ram_addr,
    output logic [15:0] ram_wdata,
    input  logic [15:0] ram_rdata,
    // Kickstart: 512 KiB, and the extension ROM in the 512 KiB above it. A
    // request lasts one clock, in phase 5. Its data is used from the clock edge
    // that ends the next phase 1 until the next request.
    output logic        rom_req,
    output logic [19:1] rom_addr,
    input  logic [15:0] rom_rdata,

    // Expansion port, for Zorro II boards on the CPU's bus. A board claims an
    // address in 200000-9FFFFF or E80000-EFFFFF with exp_sel, which it decodes
    // from cpu_addr alone, and ends the cycle with exp_ready. exp_sel = 0 and the
    // interrupts at 1 leave the port empty.
    input  logic        exp_sel, exp_ready,
    input  logic [15:0] exp_rdata,
    input  logic        exp_int2_n, exp_int6_n,

    // The A600's IDE port. ide_rd and ide_wr are levels, as long as the 68000's data
    // strobes; selects, register and write data are steady while one is high. A drive
    // takes a write at the rise, and has a read's data one clock after it. The data
    // is as the 68000 sees it. Without a drive: ide_rdata = 7FFF, as the port's pull-down makes it, the others 0.
    output logic [1:0]  ide_cs_n,
    output logic [2:0]  ide_addr,
    output logic        ide_rd, ide_wr,
    output logic [15:0] ide_wdata,
    input  logic [15:0] ide_rdata,
    input  logic        ide_wait, ide_irq,

    // Floppy drives and their images, word addressed within each one: an ADF, or with
    // fd_raw 168 raw tracks (floppy_tracks.sv).
    input  logic [DRIVES-1:0] fd_connected, fd_disk_in, fd_protect, fd_raw,
    output logic [DRIVES-1:0] fd_req, fd_we,
    output logic [20:0]       fd_addr  [DRIVES],
    output logic [15:0]       fd_wdata [DRIVES],
    input  logic [DRIVES-1:0] fd_ack,
    input  logic [15:0]       fd_rdata,
    output logic [DRIVES-1:0] fd_writing, fd_led,

    // Video: 12-bit RGB at up to 14 MHz per pixel, or 28 MHz in ECS Denise's
    // super high resolution. x counts 14 MHz pixels
    // from the start of Agnus's line.
    output logic [11:0] rgb,
    output logic        hsync_n, vsync_n, csync_n, hblank, vblank,
    output logic        long_field,
    output logic [9:0]  video_x,
    output logic [10:0] video_y,

    output logic signed [15:0] audio_l, audio_r,
    output logic        power_led,

    // Keyboard events (raw key codes) and controllers (active low:
    // {right, left, down, up}).
    input  logic        key_valid,
    input  logic [6:0]  key_code,
    input  logic        key_up,
    output logic        key_ready, caps_led,
    input  logic [3:0]  joy0_n, joy1_n,
    input  logic [1:0]  fire0_n, fire1_n,  // {second button, first button}
    input  logic [1:0]  mid_n,             // third button of each port
    input  logic [7:0]  pot_pos [4],

    // Serial and parallel ports.
    input  logic        ser_rxd, ser_dsr_n, ser_cts_n, ser_cd_n,
    output logic        ser_txd, ser_rts_n, ser_dtr_n,
    input  logic [7:0]  par_i,
    output logic [7:0]  par_o, par_oe,
    output logic        par_strobe_n,
    input  logic        par_ack_n, par_busy, par_pout, par_sel,
    output logic        par_busy_o, par_pout_o, par_sel_o,   // 0 pulls the line low

    // Bus observation for tests.
    output logic [3:0]  dbg_owner,
    output logic [7:0]  dbg_hpos,
    output rga_t        dbg_rga,
    output logic        dbg_rga_we,
    output logic [15:0] dbg_cdb
);
    // Clocking and reset. --------------------------------------------------------
    logic [2:0] phase_q = 3'd0;
    always_ff @(posedge clk) phase_q <= phase_q + 3'd1;
    assign phase = phase_q;
    wire cck_end = phase == 3'd7;
    assign cpu_clk_en_p = phase == 3'd3 || phase == 3'd7;
    assign cpu_clk_en_n = phase == 3'd1 || phase == 3'd5;

    logic kb_reset, sys_rst, chip_rst;
    always_ff @(posedge clk) begin
        sys_rst  <= rst || kb_reset;
        chip_rst <= rst || kb_reset || cpu_reset_out;
    end
    assign cpu_reset_in_n = !sys_rst;
    assign cpu_halt_in_n  = !sys_rst;

    // Gary. ------------------------------------------------------------------------
    logic ovl, chip_req, chip_is_reg, chip_grant;
    logic sel_rom, sel_ciaa, sel_ciab, sel_exp, sel_none, sel_ide, sel_gayle, sel_id;
    logic [21:1] chip_addr;
    gary gary_i (.clk, .rst(chip_rst), .phase, .addr(cpu_addr), .as_n(cpu_as_n), .rw(cpu_rw),
        .dtack_n(cpu_dtack_n), .vpa_n(cpu_vpa_n), .berr_n(cpu_berr_n), .ovl, .slow_ram,
        .gayle(gayle_fitted), .ide_wait, .exp_sel, .exp_ready, .chip_req,
        .chip_is_reg, .chip_addr, .chip_grant, .sel_rom, .sel_ciaa, .sel_ciab, .sel_exp, .sel_none,
        .sel_ide, .sel_gayle, .sel_id);

    wire         strobe = !(cpu_uds_n && cpu_lds_n);
    logic [7:0]  gayle_dout;
    logic        gayle_int2_n;
    gayle gayle_i (.clk, .rst(chip_rst), .sel_reg(sel_gayle), .sel_id, .addr(cpu_addr[13:12]), .rd(!cpu_uds_n && cpu_rw),
        .wr(!cpu_uds_n && !cpu_rw), .wdata(cpu_dout[15:8]), .rdata(gayle_dout), .ide_irq, .int2_n(gayle_int2_n));
    assign ide_cs_n  = {!cpu_addr[12], cpu_addr[12]};
    assign ide_addr  = cpu_addr[4:2];
    assign ide_rd    = sel_ide && strobe && cpu_rw;
    assign ide_wr    = sel_ide && strobe && !cpu_rw;
    assign ide_wdata = cpu_dout;

    // Agnus and the chip bus. --------------------------------------------------------
    rga_t        rga;
    logic        rga_we, rga_dma, mem_req, mem_cyc, mem_we, blt_drive, dsk_take, dsk_drive;
    logic [1:0]  mem_be;
    logic [21:1] mem_addr;
    logic [15:0] cdb, blt_dout, agnus_dout, denise_dout, paula_dout, dsk_word;
    logic [7:0]  hpos;
    logic [10:0] vpos;
    logic        int_vertb, int_blit, dmaen, line_start, frame_start, dmal;
    logic [4:0]  dmacon_low;
    logic        beam_hsync_n, beam_vsync_n, beam_csync_n, beam_hblank, beam_vblank;
    agnus agnus_i (.clk, .rst(chip_rst), .phase, .ntsc, .chipset(agnus_type), .chip_mask, .cpu_req(chip_req), .cpu_is_reg(chip_is_reg),
        .cpu_we(!cpu_rw), .cpu_be({!cpu_uds_n, !cpu_lds_n}), .cpu_addr(chip_addr), .cpu_grant(chip_grant),
        .dmal, .rga, .rga_we, .rga_dma, .mem_req, .mem_cyc, .mem_we, .mem_be, .mem_addr, .mem_words(), .blt_dout,
        .blt_drive, .dsk_take, .dsk_drive, .cdb, .reg_dout(agnus_dout), .hpos, .vpos, .int_vertb, .int_blit,
        .dma_aud_dsk_en(dmaen), .dmacon_low, .hsync_n(beam_hsync_n), .vsync_n(beam_vsync_n),
        .csync_n(beam_csync_n), .hblank(beam_hblank), .vblank(beam_vblank), .lof(long_field), .line_start,
        .frame_start, .slot_owner(dbg_owner));

    // The data bus keeps its last value when nothing drives it.
    logic [15:0] cdb_hold;
    wire cpu_reg_read = chip_grant && chip_is_reg && cpu_rw;
    wire reg_readable = rga >= R_DMACONR && rga <= R_INTREQR && rga != R_DSKDATR ||
                        rga == R_DENISEID && denise_type >= ECS;
    always_comb begin
        if (blt_drive)                             cdb = blt_dout;
        else if (dsk_drive)                        cdb = dsk_word;
        else if (mem_cyc && !mem_we)               cdb = ram_rdata;
        else if (chip_grant && !cpu_rw)            cdb = cpu_dout;
        else if (cpu_reg_read && reg_readable)     cdb = agnus_dout | denise_dout | paula_dout;
        else                                       cdb = cdb_hold;
    end
    always_ff @(posedge clk) if (cck_end) cdb_hold <= cdb;

    assign ram_req   = mem_req;
    assign ram_we    = mem_we;
    assign ram_be    = mem_be;
    assign ram_addr  = mem_addr;
    assign ram_wdata = cdb;

    // Denise. ------------------------------------------------------------------------
    denise denise_i (.clk, .rst(chip_rst), .phase, .chipset(denise_type), .rga, .rga_we, .clx_read(cpu_reg_read && rga == R_CLXDAT),
        .cdb, .reg_dout(denise_dout), .joy0_n, .joy1_n, .rgb);
    // A pixel leaves Denise one slot late, so the beam signals that go with it wait too.
    logic [7:0] video_h;
    always_ff @(posedge clk)
        if (cck_end) begin
            {video_h, video_y, hblank, vblank} <= {hpos, vpos, beam_hblank, beam_vblank};
            {hsync_n, vsync_n, csync_n} <= {beam_hsync_n, beam_vsync_n, beam_csync_n};
        end
    assign video_x = {video_h, phase[2:1]};

    // Paula. -------------------------------------------------------------------------
    logic dsk_rd_n, dsk_wd, dsk_wg, int2_n, int6_n;
    logic signed [14:0] pa_l, pa_r;
    paula paula_i (.clk, .rst(chip_rst), .phase, .rga, .rga_we, .rga_dma, .cpu_read(cpu_reg_read), .cdb,
        .reg_dout(paula_dout), .dmaen, .dmacon_low, .dmal, .dsk_take, .dsk_word, .int_vertb, .int_blit,
        .line_start, .int2_n(int2_n && exp_int2_n && gayle_int2_n), .int6_n(int6_n && exp_int6_n),
        .ipl_n(cpu_ipl_n), .dsk_rd_n, .dsk_wd, .dsk_wg, .rxd(ser_rxd), .txd(ser_txd),
        .pot_btn_n({fire1_n[1], mid_n[1], fire0_n[1], mid_n[0]}), .pot_pos, .pot_driven('0), .pot_low(), .audio_l(pa_l), .audio_r(pa_r));
    a500_audio audio_i (.clk, .rst, .cck_end, .led_filter(power_led), .in_l(pa_l), .in_r(pa_r),
        .out_l(audio_l), .out_r(audio_r));

    // CIAs, clocked by E. The bus is sampled while E is high. ---------------------------
    logic       e_q, ciaa_sel, ciab_sel, cia_we;
    logic [3:0] cia_rs;
    logic [7:0] ciaa_din, ciab_din, ciaa_dout, ciab_dout;
    wire        e_fall = e_q && !cpu_e, e_rise = !e_q && cpu_e;
    always_ff @(posedge clk) begin
        e_q <= cpu_e;
        if (cpu_e) begin
            ciaa_sel <= sel_ciaa && !cpu_vma_n; ciab_sel <= sel_ciab && !cpu_vma_n;
            cia_we   <= !cpu_rw;
            ciaa_din <= cpu_dout[7:0]; ciab_din <= cpu_dout[15:8];
        end
        if (!cpu_as_n) cia_rs <= cpu_addr[11:8];
    end

    logic [7:0] a_pa_o, a_pa_oe, b_pa_o, b_pa_oe, b_pb_o, b_pb_oe;
    logic       a_cnt_o, a_sp_o, kclk, kdat, chng_n, wpro_n, tk0_n, rdy_n, index_n;
    wire        kdat_line = kdat && a_sp_o;
    cia8520 ciaa (.clk, .rst(chip_rst), .tick(e_fall), .e_rise, .sel(ciaa_sel), .we(cia_we), .rs(cia_rs),
        .din(ciaa_din), .dout(ciaa_dout), .irq_n(int2_n),
        .pa_i({fire1_n[0], fire0_n[0], rdy_n, tk0_n, wpro_n, chng_n, 2'b11}), .pb_i(par_i),
        .pa_o(a_pa_o), .pa_oe(a_pa_oe), .pb_o(par_o), .pb_oe(par_oe), .pc_n(par_strobe_n),
        .flag_n(par_ack_n), .tod(beam_vsync_n), .cnt_i(kclk && a_cnt_o), .sp_i(kdat_line),
        .cnt_o(a_cnt_o), .sp_o(a_sp_o));
    assign ovl       = !a_pa_oe[0] || a_pa_o[0];
    assign power_led = a_pa_oe[1] && !a_pa_o[1];

    // CIA B's serial pins share the parallel port's BUSY and POUT lines with its
    // port A, so a program can clock the serial register and the timers by hand.
    logic b_cnt_o, b_sp_o;
    assign par_busy_o = b_sp_o  && (!b_pa_oe[0] || b_pa_o[0]);
    assign par_pout_o = b_cnt_o && (!b_pa_oe[1] || b_pa_o[1]);
    assign par_sel_o  = !b_pa_oe[2] || b_pa_o[2];
    wire busy_line = par_busy && par_busy_o;
    wire pout_line = par_pout && par_pout_o;
    cia8520 ciab (.clk, .rst(chip_rst), .tick(e_fall), .e_rise, .sel(ciab_sel), .we(cia_we), .rs(cia_rs),
        .din(ciab_din), .dout(ciab_dout), .irq_n(int6_n),
        .pa_i({2'b11, ser_cd_n, ser_cts_n, ser_dsr_n, par_sel, pout_line, busy_line}), .pb_i(8'hFF),
        .pa_o(b_pa_o), .pa_oe(b_pa_oe), .pb_o(b_pb_o), .pb_oe(b_pb_oe), .pc_n(),
        .flag_n(index_n), .tod(beam_hsync_n), .cnt_i(pout_line), .sp_i(busy_line),
        .cnt_o(b_cnt_o), .sp_o(b_sp_o));
    assign ser_rts_n = !b_pa_oe[6] || b_pa_o[6];
    assign ser_dtr_n = !b_pa_oe[7] || b_pa_o[7];

    // Keyboard and drives. ---------------------------------------------------------------
    a500_keyboard keyboard_i (.clk, .rst, .cck_end, .key_valid, .key_code, .key_up, .key_ready, .kclk, .kdat,
        .kdat_line, .caps_led, .reset_combo(kb_reset));

    wire [7:0] dsk_ctl = b_pb_o | ~b_pb_oe;       // undriven lines are pulled up
    logic [DRIVES-1:0] d_chng_n, d_wpro_n, d_tk0_n, d_rdy_n, d_index_n, d_rd_n;
    for (genvar i = 0; i < DRIVES; i++) begin : df
        floppy_drive #(.EXTERNAL(i != 0)) drive (.clk, .rst, .cck_end, .connected(fd_connected[i]),
            .sel_n(dsk_ctl[3+i]), .mtr_n(dsk_ctl[7]),
            .step_n(dsk_ctl[0]), .dir(dsk_ctl[1]), .side_n(dsk_ctl[2]), .chng_n(d_chng_n[i]),
            .wpro_n(d_wpro_n[i]), .tk0_n(d_tk0_n[i]), .rdy_n(d_rdy_n[i]), .index_n(d_index_n[i]),
            .rd_n(d_rd_n[i]), .wr_pulse(dsk_wd), .wr_gate(dsk_wg && !dsk_ctl[3+i]), .led(fd_led[i]),
            .disk_in(fd_disk_in[i]), .write_protect(fd_protect[i]), .raw(fd_raw[i]), .mem_req(fd_req[i]), .mem_we(fd_we[i]),
            .mem_addr(fd_addr[i]), .mem_wdata(fd_wdata[i]), .mem_ack(fd_ack[i]), .mem_rdata(fd_rdata),
            .writing(fd_writing[i]));
    end
    assign chng_n   = &d_chng_n;
    assign wpro_n   = &d_wpro_n;
    assign tk0_n    = &d_tk0_n;
    assign rdy_n    = &d_rdy_n;
    assign index_n  = &d_index_n;
    assign dsk_rd_n = &d_rd_n;

    // ROM and the CPU's read data. ----------------------------------------------------------
    logic rom_done;
    always_ff @(posedge clk) begin
        rom_req <= 1'b0;
        if (rst || cpu_as_n) rom_done <= 1'b0;
        else if (phase == 3'd4 && sel_rom && !rom_done) begin
            rom_req <= 1'b1; rom_done <= 1'b1; rom_addr <= {ext_rom && cpu_addr[23:19] == 5'b11100, cpu_addr[18:1]};
        end
    end

    // A CPU read of a register that no chip drives gets the word that DMA left on
    // the chip bus in the slot before. After a slot without DMA the bus has
    // floated high with OCS chips. On an A500+ it still has the last word that went
    // over it (photo: vAmigaTS rdram).
    logic dma_before;
    always_ff @(posedge clk) if (cck_end) dma_before <= mem_cyc && !chip_grant;
    wire undriven = cpu_reg_read && !reg_readable && !dma_before && denise_type < ECS;

    logic [15:0] bus_hold;                        // last value on the CPU's data bus
    wire autoconfig = cpu_addr[23:19] == 5'b11101;
    always_comb begin
        cpu_din = bus_hold;
        if (sel_rom)       cpu_din = rom_rdata;
        else if (sel_exp)  cpu_din = exp_rdata;
        else if (sel_ide)  cpu_din = ide_rdata;
        else if (sel_gayle || sel_id) cpu_din[15:8] = gayle_dout;
        else if (sel_none && autoconfig) cpu_din = 16'hFFFF;     // no board answers
        else if (sel_ciaa || sel_ciab) begin
            if (sel_ciab) cpu_din[15:8] = ciab_dout;
            if (sel_ciaa) cpu_din[7:0]  = ciaa_dout;
        end else if (chip_grant) cpu_din = undriven ? 16'hFFFF : cdb;
    end
    always_ff @(posedge clk)
        if (!cpu_as_n && strobe) bus_hold <= cpu_rw ? cpu_din : cpu_dout;

    assign dbg_hpos = hpos;
    assign dbg_rga = rga;
    assign dbg_rga_we = rga_we;
    assign dbg_cdb = cdb;
    wire unused = &{1'b0, frame_start, a_pa_o[7:2], a_pa_oe[7:2], b_pa_o[5:3], b_pa_oe[5:3]};
endmodule
