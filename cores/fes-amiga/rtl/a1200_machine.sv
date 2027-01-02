// SPDX-License-Identifier: GPL-3.0-or-later
// The A1200 without its processor: Alice (agnus.sv), Lisa and Paula, the CIAs, and
// Gayle's address decoding. The 68EC020 sits on the other side of its own 32-bit bus.
//
// One clock, twice the CPU clock and eight times the colour clock: 28.37516 MHz PAL,
// 28.63636 MHz NTSC. phase counts its eight clocks per colour clock. The CPU clock
// rises at the end of the odd phases.
//
//   000000-1FFFFF  chip RAM, 32 bits; the ROM replaces it while OVL is high
//   200000-9FFFFF  whatever is in the trapdoor claims with exp_sel
//   BF0000-BFFFFF  CIAs, 16 bits: A when A12 is low, B when A13 is low
//   DA0000-DAFFFF, DE1000-DE1FFF  Gayle (gayle.sv) and the IDE port, 16 bits
//   DF0000-DFFFFF  custom registers, 16 bits
//   E00000-E7FFFF  extension ROM if there is one
//   E80000-EFFFFF  Zorro II configuration space, for the trapdoor
//   F80000-FFFFFF  Kickstart, 32 bits
// Everything else ends at once and reads as ones.
//
// CD32 makes it that machine: Akiko (akiko.sv) at B80000-B87FFF instead of Gayle, with
// the drive's controller, the save memory and pads behind it, and CIA A's overlay
// line, once it has let go of the ROM, mutes the disc's sound.
//
// A4000 makes it an A4000's main board: Fat Gary's and Ramsey's registers (fat_gary.sv) at
// DE0000 and an IDE port at DD2020 instead of Gayle, and no trapdoor. The processor there has
// 32 address lines, and a cycle that nobody answers takes time or ends in a bus error.
//   DC0000-DCFFFF  the clock, which isn't there: reads as ones
//   DD2020-DD203F  the IDE port's command block, the byte registers at DD2022 + 4n
//   DD303A         its control block; bit 15 of DD3020 is its interrupt
//   DE0000-DEFFFF  Fat Gary and Ramsey
//   F00000-F7FFFF  the socket for a diagnostic ROM, empty: reads as ones
module a1200_machine
    import amiga_pkg::*;
#(
    parameter int DRIVES = 1,             // 1 to 4; DF0 is the internal drive
    parameter bit CD32 = 1'b0,
    parameter bit A4000 = 1'b0,           // not with CD32
    parameter int PAL_HZ = 28_375_160, NTSC_HZ = 28_636_364     // clk, by ntsc, for the disc and Fat Gary
) (
    input  logic        clk, rst,         // rst: power-on or host reset
    input  logic        ntsc,
    input  logic        ext_rom,          // 512 KiB extension ROM at E00000
    output logic [2:0]  phase,

    // 68EC020 bus. Inputs from the CPU are registered on clk.
    output logic        cpu_clk_en_p, cpu_clk_en_n,
    output logic        cpu_reset_in_n,
    input  logic        cpu_reset_out,    // the RESET instruction, active high
    input  logic [23:0] cpu_addr,
    input  logic        cpu_beyond,       // the A4000's: A31 to A24 are not all 0, and the card has nothing there
    input  logic        cpu_as_n, cpu_rw,
    input  logic [2:0]  cpu_fc,
    input  logic [1:0]  cpu_siz,
    input  logic [31:0] cpu_dout,
    output logic [31:0] cpu_din,
    output logic [1:0]  cpu_dsack_n,
    output logic        cpu_berr_n, cpu_avec_n,
    output logic [2:0]  cpu_ipl_n,

    // Chip RAM: 2 MiB, 64 bits. A request lasts one clock, in phase 1. The clock
    // edges that end phases 5, 6 and 7 use the data of a read.
    output logic        ram_req, ram_we,
    output logic [7:0]  ram_be,           // bit 7 is the byte with the lowest address
    output logic [20:3] ram_addr,
    output logic [63:0] ram_wdata,
    input  logic [63:0] ram_rdata,
    // Kickstart: 512 KiB, and the extension ROM in the 512 KiB above it. A request
    // lasts one clock, in any phase. rom_valid comes with the data, which then stays
    // until the next request.
    output logic        rom_req,
    output logic [19:2] rom_addr,
    input  logic        rom_valid,
    input  logic [31:0] rom_rdata,

    // The trapdoor: 32 bits on the CPU's bus. A board claims an address in
    // 200000-9FFFFF or E80000-EFFFFF with exp_sel, which it decodes from cpu_addr
    // alone, and ends the cycle with exp_ready, when exp_rdata is there.
    input  logic        exp_sel, exp_ready,
    input  logic [31:0] exp_rdata,
    input  logic        exp_int2_n, exp_int6_n,

    // The IDE port, as in a500_machine.sv. Without a drive: ide_rdata = 7FFF, the others 0.
    output logic [1:0]  ide_cs_n,
    output logic [2:0]  ide_addr,
    output logic        ide_rd, ide_wr,
    output logic [15:0] ide_wdata,
    input  logic [15:0] ide_rdata,
    input  logic        ide_wait, ide_irq,

    // Floppy images, word addressed within each one: an ADF, or with
    // fd_raw 168 raw tracks (floppy_tracks.sv).
    input  logic [DRIVES-1:0] fd_connected, fd_disk_in, fd_protect, fd_raw,
    output logic [DRIVES-1:0] fd_req, fd_we,
    output logic [20:0]       fd_addr  [DRIVES],
    output logic [15:0]       fd_wdata [DRIVES],
    input  logic [DRIVES-1:0] fd_ack,
    input  logic [15:0]       fd_rdata,
    output logic [DRIVES-1:0] fd_writing, fd_led,

    // Video: 24-bit RGB, a new pixel of 35 ns every clock. x counts pairs of them from
    // the start of Alice's line; the first of a pair is there while phase is odd.
    output logic [23:0] rgb,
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

    // The CD32's own: the disc (cd32_drive.sv), the save memory's other side
    // (eeprom_24c08.sv) and the pads' buttons (cd32_pad.sv), for a pad that is there
    // instead of a joystick.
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
    logic [5:0] e_cnt = 6'd0;                     // the CIAs' E clock: 24 clocks low, 16 high
    always_ff @(posedge clk) begin
        phase_q <= phase_q + 3'd1;
        e_cnt   <= e_cnt == 6'd39 && phase_q == 3'd7 ? 6'd0 : e_cnt == 6'd39 ? e_cnt : e_cnt + 6'd1;
    end
    assign phase = phase_q;
    wire cck_end = phase == 3'd7;
    assign cpu_clk_en_p = phase[0];
    assign cpu_clk_en_n = !phase[0];

    logic kb_reset, sys_rst, chip_rst;
    always_ff @(posedge clk) begin
        sys_rst  <= rst || kb_reset;
        chip_rst <= rst || kb_reset || cpu_reset_out;
    end
    assign cpu_reset_in_n = !sys_rst;

    // Address decoding. --------------------------------------------------------------
    logic ovl, chip_grant;
    wire start    = !cpu_as_n && cpu_fc != 3'd7 && !cpu_beyond;
    wire low_2m   = cpu_addr[23:21] == 3'b000;
    wire is_chip  = low_2m && !ovl;
    wire is_reg   = cpu_addr[23:16] == 8'hDF;
    wire is_cia   = cpu_addr[23:16] == 8'hBF;
    wire is_ideirq = A4000 && cpu_addr[12] && !cpu_addr[1];
    wire is_ide   = A4000 ? cpu_addr[23:13] == {8'hDD, 3'b001} && cpu_addr[5] && !is_ideirq : cpu_addr[23:15] == {8'hDA, 1'b0};
    wire is_id    = !A4000 && cpu_addr[23:12] == 12'hDE1;
    wire is_gary  = A4000 && cpu_addr[23:16] == 8'hDE;
    wire is_quiet = A4000 && (cpu_addr[23:16] == 8'hDC || cpu_addr[23:19] == 5'b11110);
    // 16-bit registers behind Gayle, or the A4000's IDE port.
    wire is_gayle = !CD32 && (cpu_addr[23:16] == (A4000 ? 8'hDD : 8'hDA) || is_id);
    wire is_akiko = CD32 && cpu_addr[23:15] == {8'hB8, 1'b0};
    wire is_ext   = ext_rom && cpu_addr[23:19] == 5'b11100;
    wire is_rom   = cpu_addr[23:19] == 5'b11111 || is_ext || (low_2m && ovl);
    wire is_exp   = exp_sel && (!low_2m && (!cpu_addr[23] || cpu_addr[23:21] == 3'b100) || cpu_addr[23:19] == 5'b11101);
    wire sel_cia  = start && is_cia;
    wire sel_rom  = start && is_rom;

    // A cycle for chip RAM or a register is offered to Alice until it gets a slot.
    // The request is sampled at the end of a slot and competes for the next one.
    // Akiko's DMA takes the processor's place for a slot, and they take turns.
    logic chip_req, chip_done, slot_req, slot_grant, dma_req, dma_we;
    logic dma_turn, dma_slot;             // the slot to come is Akiko's; so is this one
    logic [20:2] dma_addr;
    logic [31:0] dma_wdata;
    logic [3:0]  dma_be;
    wire  cpu_wants = start && (is_chip || is_reg) && !chip_done && !chip_grant;
    wire  dma_grant = slot_grant && dma_slot;
    assign chip_grant = slot_grant && !dma_slot;
    assign slot_req   = chip_req || dma_turn;
    always_ff @(posedge clk)
        if (chip_rst) {chip_req, chip_done, dma_turn, dma_slot} <= '0;
        else begin
            if (cck_end) begin
                dma_turn <= dma_req && !dma_grant && (dma_turn || !cpu_wants || chip_grant);
                chip_req <= cpu_wants;
            end
            if (phase == 3'd0) dma_slot <= dma_turn;
            if (cpu_as_n) chip_done <= 1'b0; else if (chip_grant) chip_done <= 1'b1;
        end
    wire         bus_reg   = is_reg && !dma_turn;
    wire         bus_we    = dma_turn ? dma_we : !cpu_rw;
    wire  [31:0] bus_wdata = dma_slot ? dma_wdata : cpu_dout;
    wire  [20:1] bus_addr  = dma_turn ? {dma_addr, 1'b0} : cpu_addr[20:1];

    // How each cycle ends. The processor takes the data two clocks after it has seen
    // DSACK, at the end of an even phase; a slot's data is there from phase 5.
    logic rom_wait, rom_done, cia_on, cia_ack;
    logic [2:0] io_time;                  // clocks into a cycle of Gayle's or Fat Gary's
    logic lost_done, lost_berr;           // Fat Gary ends a cycle that nobody answers
    wire  lost = A4000 && !cpu_as_n && cpu_fc != 3'd7 && (cpu_beyond ||
        !(is_chip || is_reg || is_cia || is_rom || is_exp || is_gayle || is_gary || is_quiet));
    logic [1:0] ack;
    always_comb begin
        ack = 2'b11;
        if (start) begin
            if (is_chip || is_reg) begin
                if (chip_grant && phase >= 3'd3) ack = is_reg ? 2'b01 : 2'b00;
            end else if (is_cia)   begin if (cia_ack) ack = 2'b01; end
            else if (is_rom)       begin if (rom_done) ack = 2'b00; end
            else if (is_exp)       begin if (exp_ready) ack = 2'b00; end
            else if (is_gayle)     begin if (io_time == 3'd5 && !(is_ide && ide_wait)) ack = 2'b01; end
            else if (is_gary)      begin if (io_time == 3'd5) ack = 2'b00; end
            else if (!lost)        ack = 2'b00;
        end
        if (lost_done) ack = 2'b00;
    end
    assign cpu_dsack_n = ack;
    // Function code 7: interrupts have automatic vectors, and nothing else is there.
    wire cpu_space = !cpu_as_n && cpu_fc == 3'd7;
    assign cpu_avec_n = !(cpu_space && cpu_addr[19:16] == 4'hF);
    assign cpu_berr_n = !(cpu_space && cpu_addr[19:16] != 4'hF) && !lost_berr;

    // Which of the four bytes the processor writes on a 32-bit port.
    logic [3:0] cpu_be;
    always_comb begin
        automatic logic [3:0] n = cpu_siz == 2'd0 ? 4'b1111 : cpu_siz == 2'd1 ? 4'b1000 : cpu_siz == 2'd2 ? 4'b1100 : 4'b1110;
        cpu_be = n >> cpu_addr[1:0];
    end

    // Alice and the chip bus. --------------------------------------------------------
    rga_t        rga;
    logic        rga_we, rga_dma, mem_req, mem_cyc, mem_we, blt_drive, dsk_take, dsk_drive;
    logic [1:0]  mem_be, mem_words;
    logic [21:1] mem_addr;
    logic [15:0] cdb, blt_dout, agnus_dout, lisa_dout, paula_dout, dsk_word, ram_word;
    logic [7:0]  hpos;
    logic [10:0] vpos;
    logic        int_vertb, int_blit, dmaen, line_start, frame_start, dmal, color_read;
    logic [4:0]  dmacon_low;
    logic        beam_hsync_n, beam_vsync_n, beam_csync_n, beam_hblank, beam_vblank;
    agnus alice (.clk, .rst(chip_rst), .phase, .ntsc, .chipset(AGA), .chip_mask(2'b11), .cpu_req(slot_req), .cpu_is_reg(bus_reg),
        .cpu_we(bus_we), .cpu_be(2'b11), .cpu_addr({1'b0, bus_addr}), .cpu_grant(slot_grant),
        .dmal, .rga, .rga_we, .rga_dma, .mem_req, .mem_cyc, .mem_we, .mem_be, .mem_addr, .mem_words, .blt_dout,
        .blt_drive, .dsk_take, .dsk_drive, .cdb, .reg_dout(agnus_dout), .hpos, .vpos, .int_vertb, .int_blit,
        .dma_aud_dsk_en(dmaen), .dmacon_low, .hsync_n(beam_hsync_n), .vsync_n(beam_vsync_n),
        .csync_n(beam_csync_n), .hblank(beam_hblank), .vblank(beam_vblank), .lof(long_field), .line_start,
        .frame_start, .slot_owner(dbg_owner));

    // The data bus keeps its last value when nothing drives it.
    logic [15:0] cdb_hold;
    wire cpu_reg_read = chip_grant && is_reg && cpu_rw;
    wire reg_readable = rga >= R_DMACONR && rga <= R_INTREQR && rga != R_DSKDATR || rga == R_DENISEID ||
                        rga[8:6] == 3'b110 && color_read;
    always_comb begin
        case (mem_addr[2:1])
            2'd0:    ram_word = ram_rdata[63:48];
            2'd1:    ram_word = ram_rdata[47:32];
            2'd2:    ram_word = ram_rdata[31:16];
            default: ram_word = ram_rdata[15:0];
        endcase
        if (blt_drive)                             cdb = blt_dout;
        else if (dsk_drive)                        cdb = dsk_word;
        else if (mem_cyc && !mem_we)               cdb = ram_word;
        else if (slot_grant && (dma_slot ? dma_we : !cpu_rw)) cdb = bus_wdata[31:16];
        else if (cpu_reg_read && reg_readable)     cdb = agnus_dout | lisa_dout | paula_dout;
        else                                       cdb = cdb_hold;
    end
    always_ff @(posedge clk) if (cck_end) cdb_hold <= cdb;

    // The processor writes up to 32 bits in its slot, everybody else 16.
    assign ram_req   = mem_req;
    assign ram_we    = mem_we;
    assign ram_addr  = mem_addr[20:3];
    assign ram_wdata = slot_grant ? {2{bus_wdata}} : {4{cdb}};
    assign ram_be    = slot_grant ? {dma_slot ? dma_be : cpu_be, 4'b0000} >> {mem_addr[2], 2'b00} : {mem_be, 6'b000000} >> {mem_addr[2:1], 1'b0};

    // Lisa. ----------------------------------------------------------------------------
    wire [63:0] fetch = ram_rdata << {mem_addr[2:1], 4'b0000};
    lisa lisa_i (.clk, .rst(chip_rst), .phase, .rga, .rga_we, .rga_dma(rga_dma && mem_words != 2'd0),
        .clx_read(cpu_reg_read && rga == R_CLXDAT), .cdb, .fetch, .color_read, .reg_dout(lisa_dout), .joy0_n, .joy1_n, .rgb);
    // A pixel leaves Lisa one slot late, so the beam signals that go with it wait too.
    logic [7:0] video_h;
    always_ff @(posedge clk)
        if (cck_end) begin
            {video_h, video_y, hblank, vblank} <= {hpos, vpos, beam_hblank, beam_vblank};
            {hsync_n, vsync_n, csync_n} <= {beam_hsync_n, beam_vsync_n, beam_csync_n};
        end
    wire [10:0] video_half = {video_h, phase} - 11'd1;
    assign video_x = video_half[10:1];

    // Paula. -------------------------------------------------------------------------
    logic dsk_rd_n, dsk_wd, dsk_wg, int2_n, int6_n, gayle_int2_n;
    logic signed [14:0] pa_l, pa_r;
    logic signed [15:0] paula_l, paula_r;
    logic        akiko_int2_n;
    logic [3:0]  pot_btn_n, pot_driven, pot_low;
    logic [7:0]  pot_charge [4];
    paula paula_i (.clk, .rst(chip_rst), .phase, .rga, .rga_we, .rga_dma, .cpu_read(cpu_reg_read), .cdb,
        .reg_dout(paula_dout), .dmaen, .dmacon_low, .dmal, .dsk_take, .dsk_word, .int_vertb, .int_blit,
        .line_start, .int2_n(int2_n && exp_int2_n && gayle_int2_n && akiko_int2_n), .int6_n(int6_n && exp_int6_n),
        .ipl_n(cpu_ipl_n), .dsk_rd_n, .dsk_wd, .dsk_wg, .rxd(ser_rxd), .txd(ser_txd),
        .pot_btn_n, .pot_pos(pot_charge), .pot_driven, .pot_low, .audio_l(pa_l), .audio_r(pa_r));
    a500_audio audio_i (.clk, .rst, .cck_end, .led_filter(power_led), .in_l(pa_l), .in_r(pa_r),
        .out_l(paula_l), .out_r(paula_r));

    // CIAs. A cycle waits for the next rise of E and ends with its fall. -----------------
    logic       ciaa_sel, ciab_sel, cia_we, cia_done;
    logic [3:0] cia_rs;
    logic [7:0] ciaa_din, ciab_din, ciaa_dout, ciab_dout;
    wire        e_fall = e_cnt == 6'd39 && cck_end, e_rise = e_cnt == 6'd23;
    assign      cia_ack = cia_on && e_cnt >= 6'd35;
    always_ff @(posedge clk)
        if (chip_rst) begin {cia_on, ciaa_sel, ciab_sel, cia_we, cia_done} <= '0; cia_rs <= '0; ciaa_din <= '0; ciab_din <= '0; end
        else begin
            if (e_cnt == 6'd22 && sel_cia && !cia_done) begin
                cia_on   <= 1'b1;                 // the cycle ends too if A12 and A13 select neither
                ciaa_sel <= !cpu_addr[12]; ciab_sel <= !cpu_addr[13]; cia_done <= 1'b1;
                cia_we   <= !cpu_rw; cia_rs <= cpu_addr[11:8];
                ciaa_din <= cpu_dout[23:16]; ciab_din <= cpu_dout[31:24];
            end else if (e_fall) {cia_on, ciaa_sel, ciab_sel} <= '0;
            if (cpu_as_n) cia_done <= 1'b0;
        end

    logic [7:0] a_pa_o, a_pa_oe, b_pa_o, b_pa_oe, b_pb_o, b_pb_oe;
    logic       a_cnt_o, a_sp_o, kclk, kdat, chng_n, wpro_n, tk0_n, rdy_n, index_n;
    wire        kdat_line = kdat && a_sp_o;
    logic [1:0] fire_n;                   // the joysticks' or the CD32's pads'
    cia8520 ciaa (.clk, .rst(chip_rst), .tick(e_fall), .e_rise, .sel(ciaa_sel), .we(cia_we), .rs(cia_rs),
        .din(ciaa_din), .dout(ciaa_dout), .irq_n(int2_n),
        .pa_i({fire_n, rdy_n, tk0_n, wpro_n, chng_n, 2'b11}), .pb_i(par_i),
        .pa_o(a_pa_o), .pa_oe(a_pa_oe), .pb_o(par_o), .pb_oe(par_oe), .pc_n(par_strobe_n),
        .flag_n(par_ack_n), .tod(beam_vsync_n), .cnt_i(kclk && a_cnt_o), .sp_i(kdat_line),
        .cnt_o(a_cnt_o), .sp_o(a_sp_o));
    wire   pa0       = !a_pa_oe[0] || a_pa_o[0];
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

    // Gayle. ---------------------------------------------------------------------------------
    // A strobe starts two clocks into the cycle, when write data is there, and lasts
    // until its end. Three clocks are enough for everything behind it. The real part's
    // cycles are longer; how long is not known here.
    always_ff @(posedge clk)
        if (chip_rst || cpu_as_n) io_time <= 3'd0;
        else if (start && (is_gayle || is_gary) && io_time != 3'd5) io_time <= io_time + 3'd1;
    wire        io_strobe = start && is_gayle && io_time >= 3'd2;
    logic [15:0] gayle_dout;
    logic [31:0] gary_dout;
    if (A4000) begin : a4000
        fat_gary #(.PAL_HZ(PAL_HZ), .NTSC_HZ(NTSC_HZ)) gary_i (.clk, .rst(chip_rst), .ntsc, .sel(start && is_gary && io_time == 3'd2 && cpu_addr[15:7] == 0
            && cpu_addr[5:2] == 0), .wr(!cpu_rw), .version(cpu_addr[6]), .be(cpu_be), .wdata(cpu_dout), .rdata(gary_dout),
            .lost, .done(lost_done), .berr(lost_berr));
        assign gayle_int2_n = !ide_irq;
        assign gayle_dout = is_ide ? ide_rdata : is_ideirq ? {ide_irq, 15'd0} : 16'hFFFF;
    end else begin : a1200
        wire        io_upper  = io_strobe && !cpu_addr[0];
        logic [7:0] gayle_reg;
        gayle #(.ID(8'hD1)) gayle_i (.clk, .rst(chip_rst), .sel_reg(!is_ide && !is_id), .sel_id(is_id), .addr(cpu_addr[13:12]),
            .rd(io_upper && !is_ide && cpu_rw), .wr(io_upper && !is_ide && !cpu_rw), .wdata(cpu_dout[31:24]), .rdata(gayle_reg),
            .ide_irq, .int2_n(gayle_int2_n));
        assign gayle_dout = is_ide ? ide_rdata : {gayle_reg, 8'hFF};
        assign {lost_done, lost_berr, gary_dout} = '0;
    end
    assign ide_cs_n  = {!cpu_addr[12], cpu_addr[12]};
    assign ide_addr  = cpu_addr[4:2];
    assign ide_rd    = io_strobe && is_ide && cpu_rw;
    assign ide_wr    = io_strobe && is_ide && !cpu_rw;
    assign ide_wdata = cpu_dout[31:16];

    // The CD32. ------------------------------------------------------------------------------
    logic [31:0] akiko_dout;
    if (CD32) begin : cd32
        // The first time that the line goes low ends the overlay; then it is the mute.
        logic overlay;
        always_ff @(posedge clk)
            if (chip_rst) overlay <= 1'b1; else if (!pa0) overlay <= 1'b0;
        assign ovl = overlay && pa0;

        logic        tx_valid, tx_ready, rx_valid, rx_ready, sec_open, sec_valid, sec_ready, sec_idle, sub_valid;
        logic [7:0]  tx_data, rx_data;
        logic [31:0] sec_data;
        logic        scl, sda_out, sda_in;
        logic signed [15:0] cd_l, cd_r;
        akiko akiko_i (.clk, .rst(chip_rst), .sel(start && is_akiko && cpu_addr[14:6] == 0), .rw(cpu_rw), .addr(cpu_addr[5:2]), .be(cpu_be),
            .wdata(cpu_dout), .rdata(akiko_dout), .int2_n(akiko_int2_n), .dma_req, .dma_we, .dma_addr, .dma_wdata, .dma_be,
            .dma_ack(dma_grant && cck_end), .dma_rdata(dma_addr[2] ? ram_rdata[31:0] : ram_rdata[63:32]),
            .tx_valid, .tx_data, .tx_ready, .rx_valid, .rx_data, .rx_ready, .sec_open, .sec_valid, .sec_data, .sec_ready, .sec_idle, .sub_valid,
            .scl_o(scl), .sda_o(sda_out), .sda_i(sda_in));
        cd32_drive #(.PAL_HZ(PAL_HZ), .NTSC_HZ(NTSC_HZ)) drive_i (.clk, .rst(chip_rst), .ntsc, .tx_valid, .tx_data, .tx_ready, .rx_valid, .rx_data, .rx_ready,
            .sec_open, .sec_valid, .sec_data, .sec_ready, .sec_idle, .sub_valid, .disc(cd_disc), .first_track(cd_first), .last_track(cd_last),
            .toc_track(cd_toc_track), .toc_data(cd_toc_data), .read_start(cd_read_start), .read_stop(cd_read_stop), .read_from(cd_read_from),
            .word_valid(cd_word_valid), .word(cd_word), .word_take(cd_word_take), .read_error(cd_read_error),
            .audio_l(cd_l), .audio_r(cd_r), .led(cd_led));
        eeprom_24c08 save_i (.clk, .rst, .scl, .sda_i(sda_out && sda_in), .sda_o(sda_in), .host_we(nv_we), .host_addr(nv_addr),
            .host_wdata(nv_wdata), .rdata(nv_rdata), .idle(nv_idle), .changed(nv_changed));

        // The disc at three quarters beside Paula, which leaves them about as loud.
        function automatic logic signed [15:0] mix(input logic signed [15:0] a, input logic signed [15:0] b);
            automatic logic signed [17:0] sum = 18'(a) + (18'(b) >>> 1) + (18'(b) >>> 2);
            return sum > 18'sd32767 ? 16'sd32767 : sum < -18'sd32768 ? -16'sd32768 : sum[15:0];
        endfunction
        always_ff @(posedge clk) begin
            audio_l <= mix(paula_l, pa0 && !overlay ? cd_l : 16'sd0);
            audio_r <= mix(paula_r, pa0 && !overlay ? cd_r : 16'sd0);
        end

        logic [1:0] pad_fire_n, pad_9, pad_drives;
        for (genvar i = 0; i < 2; i++) begin : port
            cd32_pad pad (.clk, .rst, .buttons(i == 0 ? pad0 : pad1), .pin5_low(pot_low[2*i]), .pin6_out(a_pa_oe[6+i]), .pin6(a_pa_o[6+i]),
                .fire_n(pad_fire_n[i]), .pin9(pad_9[i]), .pin9_driven(pad_drives[i]));
        end
        assign fire_n    = {pad_fitted[1] ? pad_fire_n[1] : fire1_n[0], pad_fitted[0] ? pad_fire_n[0] : fire0_n[0]};
        assign pot_btn_n = {pad_fitted[1] ? pad_9[1] : fire1_n[1], mid_n[1], pad_fitted[0] ? pad_9[0] : fire0_n[1], mid_n[0]};
        assign pot_driven = {pad_fitted[1] && pad_drives[1], 1'b0, pad_fitted[0] && pad_drives[0], 1'b0};
        // A pad's pin 9 is high again as soon as its button is up.
        assign pot_charge = '{pot_pos[0], pad_fitted[0] ? 8'd0 : pot_pos[1], pot_pos[2], pad_fitted[1] ? 8'd0 : pot_pos[3]};
    end else begin : plain
        assign ovl = pa0;
        assign {audio_l, audio_r} = {paula_l, paula_r};
        assign {akiko_dout, akiko_int2_n} = '1;
        assign fire_n    = {fire1_n[0], fire0_n[0]};
        assign pot_btn_n = {fire1_n[1], mid_n[1], fire0_n[1], mid_n[0]};
        assign pot_charge = pot_pos;
        assign pot_driven = '0;
        assign {dma_req, dma_we, dma_addr, dma_wdata, dma_be} = '0;
        assign {cd_toc_track, cd_read_start, cd_read_stop, cd_read_from, cd_word_take, cd_led, nv_rdata, nv_idle, nv_changed} = '0;
        wire unused_cd32 = &{1'b0, is_akiko, dma_grant, pot_low, cd_disc, cd_first, cd_last, cd_toc_data, cd_word_valid, cd_word,
            cd_read_error, nv_we, nv_addr, nv_wdata, pad_fitted, pad0, pad1};
    end

    // ROM and the CPU's read data. ----------------------------------------------------------
    always_ff @(posedge clk) begin
        rom_req <= 1'b0;
        if (chip_rst || cpu_as_n) begin rom_wait <= 1'b0; rom_done <= 1'b0; end
        else if (sel_rom && !rom_wait) begin
            rom_req <= 1'b1; rom_wait <= 1'b1; rom_addr <= {is_ext, cpu_addr[18:2]};
        end else if (rom_wait && rom_valid && !rom_req) rom_done <= 1'b1;
    end
    always_comb begin
        cpu_din = 32'hFFFF_FFFF;
        if (cpu_beyond)    cpu_din = 32'hFFFF_FFFF;
        else if (is_chip)  cpu_din = cpu_addr[2] ? ram_rdata[31:0] : ram_rdata[63:32];
        else if (is_reg)   cpu_din = {2{cdb}};
        else if (is_cia)   cpu_din = {2{cpu_addr[13] ? 8'hFF : ciab_dout, cpu_addr[12] ? 8'hFF : ciaa_dout}};
        else if (is_rom)   cpu_din = rom_rdata;
        else if (is_exp)   cpu_din = exp_rdata;
        else if (is_akiko) cpu_din = akiko_dout;
        else if (is_gayle) cpu_din = {2{gayle_dout}};
        else if (is_gary)  cpu_din = gary_dout;
    end

    assign dbg_hpos = hpos;
    assign dbg_rga = rga;
    assign dbg_rga_we = rga_we;
    assign dbg_cdb = cdb;
    wire unused = &{1'b0, frame_start, a_pa_o[7:2], a_pa_oe[7:2], b_pa_o[5:3], b_pa_oe[5:3]};
endmodule
