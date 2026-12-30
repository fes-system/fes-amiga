// SPDX-License-Identifier: GPL-3.0-or-later
// Simulation top: the A500 with a processor, the expansion boards and memories that follow the
// machine's memory contract to the clock. Read data is garbage until the phase
// in which the contract says it is valid.
//
// The 68000's bus belongs to the C++ bench, unless CPU_M68000 fits this
// family's own processor.
module a500_sim_top
    import amiga_pkg::*;
(
    input  logic        clk, rst, ntsc, slow_ram, ext_rom,
    input  logic [1:0]  agnus_type, denise_type, // 0 OCS, 1 ECS
    input  logic [1:0]  chip_mask,               // 0: 512 KiB, 1: 1 MiB, 3: 2 MiB of chip RAM
    input  logic        gayle,                   // an A600
    // A stand-in for a drive on the IDE port: sixteen words of memory, or nothing.
    input  logic        ide_drive, ide_irq_i,
    output logic [2:0]  phase,
    // Bench-driven 68000 bus (CPU_NONE).
    input  logic [23:1] b_addr,
    input  logic        b_as_n, b_uds_n, b_lds_n, b_rw, b_vma_n, b_e, b_reset_out,
    input  logic [2:0]  b_fc,
    input  logic [15:0] b_dout,
    // 68000 bus as seen on the machine's pins.
    output logic [23:1] o_addr,
    output logic        o_as_n, o_uds_n, o_lds_n, o_rw, o_dtack_n, o_vpa_n,
    output logic [15:0] o_din, o_dout,
    output logic [2:0]  o_fc, o_ipl_n,
    output logic        o_clk_en_p, o_clk_en_n,
    // Floppy image of DF0: a bench memory. DF1 has no disk, and is there
    // with fd_second.
    input  logic        fd_disk_in, fd_protect, fd_raw, fd_second,
    output logic        fd_req, fd_we,
    output logic [20:0] fd_addr,
    output logic [15:0] fd_wdata,
    input  logic        fd_ack,
    input  logic [15:0] fd_rdata,
    output logic        fd_led,
    // Expansion: fast RAM and the disk controller with its drive, whose sectors
    // the bench moves (ata_drive.sv).
    input  logic [1:0]  fast_ram,
    input  logic        hd_present,
    input  logic [31:0] hd_sectors,
    output logic        hd_req, hd_we,
    output logic [27:0] hd_lba,
    input  logic        hd_done, hd_buf_we,
    input  logic [7:0]  hd_buf_addr,
    input  logic [15:0] hd_buf_wdata,
    output logic [15:0] hd_buf_rdata,
    output logic [11:0] rgb,
    output logic        hsync_n, vsync_n, csync_n, hblank, vblank, long_field,
    output logic [9:0]  video_x,
    output logic [10:0] video_y,
    output logic signed [15:0] audio_l, audio_r,
    output logic        power_led,
    input  logic        key_valid, key_up,
    input  logic [6:0]  key_code,
    output logic        key_ready, caps_led,
    input  logic [3:0]  joy0_n, joy1_n,
    input  logic [1:0]  fire0_n, fire1_n, mid_n,
    input  logic        ser_rxd,
    output logic        ser_txd,
    input  logic [7:0]  par_i,
    output logic [7:0]  par_o, par_oe,
    output logic [3:0]  dbg_owner,
    output logic [7:0]  dbg_hpos,
    output logic [7:0]  dbg_rga,
    output logic        dbg_rga_we,
    output logic [15:0] dbg_cdb
);
    logic [15:0] ram [5 << 18] /* verilator public_flat_rw */;
    logic [15:0] rom [1 << 19] /* verilator public_flat_rw */;

    logic        clk_en_p, clk_en_n, reset_in_n, halt_in_n, reset_out;
    logic [23:1] addr;
    logic        as_n, uds_n, lds_n, rw, dtack_n, berr_n, vpa_n, vma_n, e;
    logic [2:0]  fc, ipl_n;
    logic [15:0] din, dout;

    logic        ram_req, ram_we, rom_req;
    logic [1:0]  ram_be;
    logic [21:1] ram_addr;
    logic [19:1] rom_addr;
    logic [15:0] ram_wdata, ram_rdata, rom_rdata;

    logic        exp_sel, exp_ready, exp_int2_n, fast_req, fast_we, ide_rd, ide_wr, ide_irq;
    logic [15:0] exp_rdata, fast_wdata, fast_rdata, ide_wdata, ide_rdata;
    logic [22:1] fast_addr;
    logic [1:0]  fast_be, ide_cs_n;
    logic [2:0]  ide_addr;
    logic [15:0] fast [1 << 22] /* verilator public_flat_rw */;

    logic [15:0] ram_q, rom_q, fast_q, noise;
    logic [2:0]  ram_wait, rom_wait, fast_wait;
    always_ff @(posedge clk) begin
        noise <= {noise[14:0], !(noise[15] ^ noise[13] ^ noise[12] ^ noise[10])};
        if (ram_req) begin
            if (ram_we) begin
                if (ram_be[1]) ram[ram_addr][15:8] <= ram_wdata[15:8];
                if (ram_be[0]) ram[ram_addr][7:0]  <= ram_wdata[7:0];
            end
            ram_q <= ram[ram_addr]; ram_wait <= 3'd3;
        end else if (ram_wait != 0) ram_wait <= ram_wait - 3'd1;
        if (rom_req) begin rom_q <= rom[rom_addr]; rom_wait <= 3'd3; end
        else if (rom_wait != 0) rom_wait <= rom_wait - 3'd1;
        if (fast_req) begin
            if (fast_we && fast_be[1]) fast[fast_addr][15:8] <= fast_wdata[15:8];
            if (fast_we && fast_be[0]) fast[fast_addr][7:0]  <= fast_wdata[7:0];
            fast_q <= fast[fast_addr]; fast_wait <= 3'd3;
        end else if (fast_wait != 0) fast_wait <= fast_wait - 3'd1;
    end
    // Requested in phase 1, valid from phase 5: four clocks later.
    assign ram_rdata = (ram_wait == 0) ? ram_q : noise;
    assign rom_rdata = (rom_wait == 0) ? rom_q : noise;
    assign fast_rdata = (fast_wait == 0) ? fast_q : noise;

    // The bench's inputs go through registers, so that no logic hangs on them
    // and the model has little to do between clock edges. The floppy image's
    // answers don't: a late ack would be taken for the next request's.
    struct packed {
        logic [1:0] agnus_type, denise_type, chip_mask;
        logic gayle, ide_drive, ide_irq;
        logic rst, ntsc, slow_ram, ext_rom, fd_disk_in, fd_protect, fd_raw, fd_second, key_valid, key_up, ser_rxd;
        logic hd_present;
        logic [1:0] fast_ram;
        logic [7:0] par_i;
        logic [6:0] key_code;
        logic [3:0] joy0_n, joy1_n;
        logic [1:0] fire0_n, fire1_n, mid_n;
    } q;
    always_ff @(posedge clk)
        q <= {agnus_type, denise_type, chip_mask, gayle, ide_drive, ide_irq_i, rst, ntsc, slow_ram, ext_rom,
              fd_disk_in, fd_protect, fd_raw, fd_second, key_valid, key_up, ser_rxd, hd_present, fast_ram, par_i, key_code,
              joy0_n, joy1_n, fire0_n, fire1_n, mid_n};

    logic [20:0] fda [2];
    logic [15:0] fdw [2];
    logic [1:0]  fdr, fdwe, fdl;
    logic [7:0]  pots [4];                       // no paddles
    always_comb for (int i = 0; i < 4; i++) pots[i] = 8'hFF;
    assign {fd_addr, fd_wdata} = {fda[0], fdw[0]};
    assign {fd_req, fd_we, fd_led} = {fdr[0], fdwe[0], fdl[0]};

    // The drive is on the A600's port or on the controller's.
    typedef struct packed {
        logic [1:0]  cs_n;
        logic [2:0]  addr;
        logic        rd, wr;
        logic [15:0] wdata;
    } ide_t;
    ide_t        gayle_ide, board_ide;
    logic        drive_irq;
    logic [15:0] drive_rdata;
    assign {ide_cs_n, ide_addr, ide_rd, ide_wr, ide_wdata} = q.gayle ? gayle_ide : board_ide;

    // The port's contract to the clock: a write is taken at the rise, and a read's
    // data is garbage in the first clock.
    logic [15:0] ide_mem [16];
    logic        ide_rd_q, ide_wr_q;
    always_ff @(posedge clk) begin
        {ide_rd_q, ide_wr_q} <= {ide_rd, ide_wr};
        if (ide_wr && !ide_wr_q) ide_mem[{ide_cs_n[0], ide_addr}] <= ide_wdata;
    end
    assign ide_irq   = drive_irq || q.ide_irq;
    assign ide_rdata = !q.ide_drive ? drive_rdata : ide_rd_q ? ide_mem[{ide_cs_n[0], ide_addr}] : noise;

    a500_machine #(.DRIVES(2)) machine (.clk, .rst(q.rst), .ntsc(q.ntsc), .agnus_type(chipset_t'(q.agnus_type)),
        .denise_type(chipset_t'(q.denise_type)), .chip_mask(q.chip_mask), .slow_ram(q.slow_ram),
        .gayle_fitted(q.gayle), .ext_rom(q.ext_rom), .phase, .cpu_clk_en_p(clk_en_p), .cpu_clk_en_n(clk_en_n),
        .cpu_reset_in_n(reset_in_n), .cpu_halt_in_n(halt_in_n), .cpu_reset_out(reset_out), .cpu_addr(addr),
        .cpu_as_n(as_n), .cpu_uds_n(uds_n), .cpu_lds_n(lds_n), .cpu_rw(rw), .cpu_fc(fc), .cpu_dout(dout),
        .cpu_din(din), .cpu_dtack_n(dtack_n), .cpu_berr_n(berr_n), .cpu_vpa_n(vpa_n), .cpu_vma_n(vma_n),
        .cpu_e(e), .cpu_ipl_n(ipl_n), .ram_req, .ram_we, .ram_be, .ram_addr, .ram_wdata, .ram_rdata,
        .rom_req, .rom_addr, .rom_rdata, .exp_sel, .exp_ready, .exp_rdata,
        .exp_int2_n, .exp_int6_n(1'b1), .ide_cs_n(gayle_ide.cs_n), .ide_addr(gayle_ide.addr), .ide_rd(gayle_ide.rd),
        .ide_wr(gayle_ide.wr), .ide_wdata(gayle_ide.wdata), .ide_rdata, .ide_wait(1'b0), .ide_irq,
        .fd_connected({q.fd_second, 1'b1}), .fd_disk_in({1'b0, q.fd_disk_in}), .fd_protect({1'b0, q.fd_protect}), .fd_raw({1'b0, q.fd_raw}),
        .fd_req(fdr), .fd_we(fdwe), .fd_addr(fda), .fd_wdata(fdw), .fd_ack({1'b0, fd_ack}), .fd_rdata,
        .fd_writing(), .fd_led(fdl), .rgb, .hsync_n, .vsync_n, .csync_n, .hblank, .vblank, .long_field,
        .video_x, .video_y, .audio_l, .audio_r, .power_led, .key_valid(q.key_valid), .key_code(q.key_code),
        .key_up(q.key_up), .key_ready, .caps_led, .joy0_n(q.joy0_n), .joy1_n(q.joy1_n), .fire0_n(q.fire0_n),
        .fire1_n(q.fire1_n), .mid_n(q.mid_n), .pot_pos(pots), .ser_rxd(q.ser_rxd), .ser_dsr_n(1'b1),
        .ser_cts_n(1'b1), .ser_cd_n(1'b1), .ser_txd, .ser_rts_n(), .ser_dtr_n(), .par_i(q.par_i), .par_o,
        .par_oe, .par_strobe_n(), .par_ack_n(1'b1), .par_busy(1'b1), .par_pout(1'b1), .par_sel(1'b1),
        .par_busy_o(), .par_pout_o(), .par_sel_o(), .dbg_owner, .dbg_hpos, .dbg_rga, .dbg_rga_we, .dbg_cdb);

    zorro expansion (.clk, .rst(q.rst || !reset_in_n || reset_out), .phase, .fast_ram(q.fast_ram), .disk(q.hd_present && !q.gayle),
        .cpu_addr(addr), .cpu_as_n(as_n), .cpu_uds_n(uds_n), .cpu_lds_n(lds_n), .cpu_rw(rw), .cpu_dout(dout),
        .exp_sel, .exp_ready, .exp_rdata, .exp_int2_n, .fast_req, .fast_we, .fast_be, .fast_addr, .fast_wdata,
        .fast_rdata, .ide_cs_n(board_ide.cs_n), .ide_addr(board_ide.addr), .ide_rd(board_ide.rd), .ide_wr(board_ide.wr),
        .ide_wdata(board_ide.wdata), .ide_rdata, .ide_irq);
    ata_drive drive (.clk, .rst(q.rst || !reset_in_n || reset_out), .ide_cs_n, .ide_addr, .ide_rd, .ide_wr,
        .ide_wdata, .ide_rdata(drive_rdata), .ide_irq(drive_irq), .led(), .present(q.hd_present), .sectors(hd_sectors),
        .cylinders(hd_sectors[24:9]), .heads(5'd16), .spt(6'd32), .disk_req(hd_req), .disk_we(hd_we),
        .disk_lba(hd_lba), .disk_done(hd_done), .disk_error(1'b0), .buf_addr(hd_buf_addr), .buf_we(hd_buf_we),
        .buf_wdata(hd_buf_wdata), .buf_rdata(hd_buf_rdata), .frozen(1'b0), .fenced());

`ifdef CPU_M68000
    m68000 cpu (.clk, .rst(q.rst), .clk_en_p, .clk_en_n, .addr, .as_n, .uds_n, .lds_n, .rw, .data_in(din),
        .data_out(dout), .data_oe(), .fc, .dtack_n, .berr_n, .vpa_n, .vma_n, .e, .ipl_n, .br_n(1'b1),
        .bg_n(), .bgack_n(1'b1), .reset_in_n, .halt_in_n, .reset_out, .halt_out(), .bus_oe());
`else
    assign addr = b_addr; assign as_n = b_as_n; assign uds_n = b_uds_n; assign lds_n = b_lds_n;
    assign rw = b_rw; assign fc = b_fc; assign dout = b_dout; assign vma_n = b_vma_n; assign e = b_e;
    assign reset_out = b_reset_out;
`endif
    assign {o_addr, o_as_n, o_uds_n, o_lds_n, o_rw, o_dtack_n, o_vpa_n} =
           {addr, as_n, uds_n, lds_n, rw, dtack_n, vpa_n};
    assign {o_din, o_dout, o_fc, o_ipl_n, o_clk_en_p, o_clk_en_n} = {din, dout, fc, ipl_n, clk_en_p, clk_en_n};
endmodule
