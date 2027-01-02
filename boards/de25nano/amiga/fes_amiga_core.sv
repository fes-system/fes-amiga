// SPDX-License-Identifier: GPL-3.0-or-later
`include "fes_computer.vh"
// The Amiga behind fes.computer 1.1 with fes.fabric.firmware-upload: the
// machine and its 68000, their memories in one SDRAM chip, the host's mailbox,
// keyboard, mouse and pads, disks in the host's memory, and the picture and
// sound for the board wrapper, which owns the clocks, the host's bus and HDMI.
//
// Everything runs on the machine's clock, 28.375 MHz PAL or 28.636 MHz NTSC,
// the SDRAM included, so memory slots and chip bus slots stand still against
// each other.
//
// AGA makes the machine an A1200, whatever ECS, GAYLE, CHIP_MASK and SLOW_RAM say: with a
// 68EC020, 2 MiB of chip RAM, and mem_clk for its SDRAM, at three times the machine's clock.
// Otherwise ECS fits the chips of an A500+, GAYLE makes that an A600. CHIP_MASK is Agnus's: 0 for
// 512 KiB of chip RAM, 1 for 1 MiB and 3 for 2 MiB. FIRMWARE_BYTES is the size of the
// Kickstart that the host uploads, 256 or 512 KiB.
//
// CARD, with AGA, gives the A1200 a processor card: a 68030 at twice the speed, on cpu_clk, and 64 MiB
// of fast RAM in the board's second SDRAM chip. The machine beside it does not change. FPU gives that
// card a 68882.
//
// A4000, with CARD, makes the whole an Amiga 4000: its main board, and the 68030 on its processor card. FAST puts
// FES's fast 680x0 on that card instead, with an FPU of its own and cpu_clk at six times clk. EXT_ROM, with FAST,
// adds a second ROM at E00000, as AROS needs it: the upload is the ROM of F80000 and then that one, 512 KiB each.
//
// GFX, with FAST, adds the graphics board (gfx_board.sv), whose memory is in the host's window as well.
//
// CD32, with AGA, makes the A1200 a CD32: the upload is its Kickstart and then its extended
// ROM, 512 KiB each. It has no floppies and no hard disk. Its disc is fes.media.atapi-cd,
// which is unit 3.
//
// The hard disk is fes.media.ata-disk, served by fes.fabric.de25-ata-paged.
// DF0 and DF1 are the drives of fes.media.pc-floppy, units 1 and 2, and the
// package's fes.media.pc-floppy-adf says that they take ADF images.
module fes_amiga_core
    import amiga_board_pkg::*;
#(
    parameter [127:0] BUILD_ID = 128'd0,
    parameter bit AGA = 1'b0,
    parameter bit CD32 = 1'b0,
    parameter bit CARD = 1'b0,
    parameter bit FPU = 1'b0,
    parameter bit A4000 = 1'b0,
    parameter bit FAST = 1'b0,
    parameter bit EXT_ROM = 1'b0,
    parameter bit GFX = 1'b0,
    parameter bit ECS = 1'b0,
    parameter bit GAYLE = 1'b0,
    parameter logic [1:0] CHIP_MASK = 2'b00,
    parameter bit SLOW_RAM = 1'b1,
    parameter int FIRMWARE_BYTES = 262144
) (
    input  logic         clk,
    input  logic         mem_clk,             // for AGA only
    input  logic         cpu_clk,             // for CARD only: twice clk, or six times for FAST
    // cold_reset sets the SDRAM up again and clears it; reset_hold holds the machine.
    input  logic         cold_reset, reset_hold,
    // The television standard, which the host chooses while the machine is held. Until settled says that clk is that
    // standard's, the SDRAM sleeps, and parked says that it does. The mailbox's answer waits for that too.
    output logic         ntsc, parked,
    input  logic         settled,
    input  logic [31:0]  gpo,
    output logic [31:0]  gpi,
    output logic         exec_reset,
    output logic         machine_held,

    output logic         cap_line_we,
    output logic [9:0]   cap_line_y,
    output logic [6:0]   cap_line_beat,
    output logic [127:0] cap_line_data,
    output logic         cap_frame_done,
    output logic [9:0]   cap_frame_width, cap_frame_height,
    output logic [6:0]   cap_frame_beats,
    output logic signed [15:0] audio_left, audio_right,

    output logic         display_request,
    output logic [6:0]   display_opcode,
    output logic [7:0]   display_index,
    output logic [15:0]  display_argument,
    input  logic         display_response_valid, display_response_error,
    input  logic [15:0]  display_response_data,
    input  logic         display_quiesced,

    // The disks' accesses to the host's window (amiga_disk_link, or amiga_cd_link).
    output logic         window_req, window_we,
    output logic [27:4]  window_addr,
    output logic [15:0]  window_be,
    output logic [127:0] window_wdata,
    input  logic         window_done,
    input  logic [127:0] window_rdata,
    output logic         save_busy,       // the save memory's copy is still under way

    // The graphics board: its accesses to the window's upper half, and where its picture is.
    input  logic         gfx_hold,
    output logic         gfx_idle,
    output logic [26:4]  gfx_address,
    output logic [6:0]   gfx_burstcount,
    output logic         gfx_read, gfx_write,
    output logic [127:0] gfx_writedata,
    output logic [15:0]  gfx_byteenable,
    input  logic         gfx_waitrequest, gfx_readdatavalid, gfx_writeresponsevalid,
    input  logic [127:0] gfx_readdata,
    output logic         gfx_show, gfx_changed,
    output logic [26:0]  gfx_start,
    output logic [15:0]  gfx_stride,
    input  logic         gfx_seen, gfx_between,       // the picture was taken; HDMI is between two
    input  logic [15:0]  gfx_pictures,

    output logic         sdram_clk, sdram_cke, sdram_ras_n, sdram_cas_n, sdram_we_n,
    output logic [1:0]   sdram_cs_n, sdram_ba, sdram_dqm,
    output logic [12:0]  sdram_a,
    output logic [15:0]  sdram_dq_o,
    output logic         sdram_dq_oe,
    input  logic [15:0]  sdram_dq_i
);

    // Host. ------------------------------------------------------------------------
    if (!GFX) begin : no_board
        assign {gfx_address, gfx_burstcount, gfx_read, gfx_write, gfx_writedata, gfx_byteenable, gfx_show, gfx_changed,
                gfx_start, gfx_stride} = '0;
        assign gfx_idle = 1'b1;
        wire unused_gfx = &{1'b0, gfx_hold, gfx_waitrequest, gfx_readdatavalid, gfx_writeresponsevalid, gfx_readdata,
                            gfx_seen, gfx_between, gfx_pictures};
    end
    logic [31:0] mailbox_gpo, mailbox_gpi;
    logic [19:0] firmware_addr;
    logic [15:0] firmware_data;
    logic [1:0]  firmware_enable;
    logic        firmware_ready;
    fes_firmware_upload #(.AW(20), .BYTES(FIRMWARE_BYTES)) firmware (
        .clk, .gpo, .gpi, .mailbox_gpo, .mailbox_gpi, .exec_reset, .ready(),
        .write_addr(firmware_addr), .write_data(firmware_data), .write_enable(firmware_enable),
        .write_ready(firmware_ready));

    logic [143:0] keyboard;
    logic [15:0]  pads;
    logic         mouse_valid;
    logic signed [15:0] mouse_dx, mouse_dy;
    logic [1:0]   mouse_buttons;
    logic         storage_request, storage_response_valid, storage_response_error;
    logic [6:0]   storage_opcode;
    logic [7:0]   storage_index;
    logic [15:0]  storage_argument, storage_response_data;
    fes_computer_mailbox_core #(
        .ENABLE_KEYBOARD(1), .ENABLE_PORTS(1), .ENABLE_AUDIO(1), .ENABLE_MOUSE(1),
        .ENABLE_ATA_DISK(!CD32), .ENABLE_PC_FLOPPY(!CD32), .ENABLE_ATAPI_CD(CD32), .ENABLE_PERSISTENCE(1), .ENABLE_MACHINE_MODEL(1), .ENABLE_SESSION_DISPLAY(1), .ENABLE_HPS_DDR_WINDOW(1)
    ) gp_mailbox (
        .clk, .gpo(mailbox_gpo), .build_id(BUILD_ID), .gpi(mailbox_gpi), .exec_reset,
        .keyboard_rows(keyboard), .controller_buttons(pads),
        .mouse_valid, .mouse_dx, .mouse_dy, .mouse_buttons, .mouse_ready(1'b1),
        .media_write_addr(), .media_write_data(), .media_write_enable(), .media_write_unit(),
        .media_write_ready(1'b1), .media_write_busy(1'b0), .media_changed(1'b0), .media_reset(1'b0), .media_frozen(),
        .media_read_req(), .media_read_addr(), .media_read_ready(1'b0), .media_read_data(8'd0),
        .save_ready(1'b0), .save_busy(1'b0), .save_size(15'd0),
        .unit0_state(), .unit0_size(), .unit1_state(), .unit1_size(),
        .display_request, .display_opcode, .display_index, .display_argument,
        .display_response_valid, .display_response_error, .display_response_data, .display_quiesced,
        .storage_request, .storage_opcode, .storage_index, .storage_argument,
        .storage_response_valid, .storage_response_error, .storage_response_data,
        .execution_accepted);

    // The model that the host sets is the television standard (fes/options.json).
    logic         execution_accepted, model_reply, model_valid, model_error, disk_valid, disk_error;
    logic [15:0]  model_data, disk_data;
    logic [3:0]   model;
    wire          for_model = storage_opcode inside {7'(`FES_COMPUTER_OPCODE_DATA_CONTROL), 7'(`FES_COMPUTER_OPCODE_DATA_INFO),
        7'(`FES_COMPUTER_OPCODE_DATA_READ), 7'(`FES_COMPUTER_OPCODE_DATA_WRITE)};
    fes_machine_model #(.MODEL_MAX(4'd1), .MEMORY_MAX(4'd0)) settings (
        .clk, .exec_reset, .execution_accepted, .request(storage_request && for_model), .opcode(storage_opcode),
        .index(storage_index), .argument(storage_argument), .response_valid(model_reply), .response_error(model_error),
        .response_data(model_data), .model, .memory());
    assign ntsc = model[0];
    always_ff @(posedge clk) model_valid <= storage_request && for_model && (model_reply || model_valid && !settled);
    assign storage_response_valid = for_model ? model_valid && settled : disk_valid;
    assign storage_response_error = for_model ? model_error : disk_error;
    assign storage_response_data  = for_model ? model_data : disk_data;

    logic [2:0]   phase;                                       // the machine's eight clocks

    // Resets. ----------------------------------------------------------------------
    // The machine PLL is held in reset with cold_reset, so the clock may stand
    // still: it asserts at once and is released on the clock. The machine and the
    // processor have a register each, to keep the reset's reach short; build.py lets
    // Quartus make copies of machine_reset.
    (* preserve, dont_merge *) logic memory_reset_n = 1'b0;
    always_ff @(posedge clk or posedge cold_reset)
        if (cold_reset) memory_reset_n <= 1'b0;
        else            memory_reset_n <= 1'b1;
    logic memory_ready, memory_closed, memory_busy, card_cleared;     // memory_busy: being cleared
    logic [24:0] clear_addr;
    amiga_memory_clear #(.HALFWORDS(AGA ? 4 : 2)) memory_clear (
        .clk, .rst(!memory_reset_n || !memory_ready), .phase, .pause(memory_closed), .busy(memory_busy), .addr(clear_addr));
    logic memory_cleared = 1'b0;
    always_ff @(posedge clk) memory_cleared <= memory_reset_n && !memory_busy && card_cleared;
    logic machine_reset = 1'b1;
    (* preserve, dont_merge *) logic cpu_reset = 1'b1;
    wire hold = exec_reset || reset_hold || !settled || !memory_reset_n || !memory_cleared;
    always_ff @(posedge clk) {machine_reset, cpu_reset} <= {2{hold}};
    assign machine_held = machine_reset;

    // Machine, processor and memory. -----------------------------------------------
    logic [2:0]  cpu_fc, cpu_ipl_n;
    logic        cpu_clk_en_p, cpu_clk_en_n, cpu_reset_in_n, cpu_reset_out;
    logic [1:0]  drive_in, drive_protect, drive_req, drive_we, drive_ack, drive_writing;
    logic [1:0]  drive_raw;
    logic [20:0] drive_addr [2];
    logic [15:0] drive_wdata [2], drive_rdata;
    logic        ide_rd, ide_wr, ide_irq;
    logic [1:0]  ide_cs_n;
    logic [2:0]  ide_addr;
    logic [15:0] ide_wdata, ide_rdata;
    logic [2:0]  present;
    logic        cd_fitted;                                    // the CD32's: a disc is in the drive
    logic        pad_in_port0;
    logic [6:0]  pad0, pad1;
    // DF1 is connected only when it has a disk as the machine starts. Kickstart
    // 1.3 polls an empty DF1 by stepping its head, without waiting for its turn at
    // the drives. When that meets a read of DF0, AmigaDOS asks for DF0's disk back.
    // hold, not machine_reset: one register for synchronous clears and a clock enable
    // is a finding of Quartus's design rules (LNT-30010).
    logic        second_drive;
    always_ff @(posedge clk) if (hold) second_drive <= drive_in[1];
    logic [23:0] rgb;
    logic [9:0]  video_x;
    logic [10:0] video_y;
    logic        key_valid, key_up, key_ready;
    logic [6:0]  key_code;
    logic [3:0]  joy0_n, joy1_n;
    logic [1:0]  fire0_n, fire1_n;
    logic [7:0]  no_paddles [4];
    always_comb for (int i = 0; i < 4; i++) no_paddles[i] = 8'hFF;
    wire expansion_reset = machine_reset || !cpu_reset_in_n || cpu_reset_out;

    logic        io_req, io_ack;
    logic [1:0]  io_be;
    logic [24:0] io_addr;
    logic [15:0] io_wdata;
    amiga_firmware kickstart (
        .clk, .rst(!memory_reset_n), .firmware_addr, .firmware_data, .firmware_enable, .firmware_ready,
        .req(io_req), .be(io_be), .addr(io_addr), .wdata(io_wdata), .ack(io_ack));

    // The hard disk is on Gayle's IDE port, or on a controller of its own if there is no
    // Gayle. Without a disk a machine has no fast RAM either, as games on floppies expect.
    // The CPU asks for the ROM or for fast RAM, never for both.
    if (!AGA) begin : a500
        logic [23:1] cpu_addr;
        logic        cpu_halt_in_n, cpu_as_n, cpu_uds_n, cpu_lds_n, cpu_rw, cpu_dtack_n, cpu_berr_n, cpu_vpa_n, cpu_vma_n, cpu_e;
        logic [15:0] cpu_din, cpu_dout;
        logic        ram_req, ram_we, rom_req;
        logic [1:0]  ram_be;
        logic [21:1] ram_addr;
        logic [19:1] rom_addr;
        logic [15:0] ram_wdata, ram_rdata, cpu_memory;       // cpu_memory: ROM and fast RAM
        logic        exp_sel, exp_ready, exp_int2_n, fast_req, fast_we;
        logic [15:0] exp_rdata, fast_wdata;
        logic [1:0]  fast_be;
        logic [22:1] fast_addr;
        logic [11:0] rgb12;
        assign rgb = {{2{rgb12[11:8]}}, {2{rgb12[7:4]}}, {2{rgb12[3:0]}}};
        typedef struct packed {
            logic [1:0]  cs_n;
            logic [2:0]  addr;
            logic        rd, wr;
            logic [15:0] wdata;
        } ide_t;
        ide_t        gayle_ide, board_ide;
        assign {ide_cs_n, ide_addr, ide_rd, ide_wr, ide_wdata} = GAYLE ? gayle_ide : board_ide;
        localparam amiga_pkg::chipset_t CHIPS = ECS ? amiga_pkg::ECS : amiga_pkg::OCS;
        a500_machine #(.DRIVES(2)) machine (
            .clk, .rst(machine_reset), .ntsc, .agnus_type(CHIPS), .denise_type(CHIPS), .chip_mask(CHIP_MASK),
            .slow_ram(SLOW_RAM), .gayle_fitted(GAYLE), .ext_rom(1'b0), .phase,
            .cpu_clk_en_p, .cpu_clk_en_n, .cpu_reset_in_n, .cpu_halt_in_n, .cpu_reset_out, .cpu_addr, .cpu_as_n,
            .cpu_uds_n, .cpu_lds_n, .cpu_rw, .cpu_fc, .cpu_dout, .cpu_din, .cpu_dtack_n, .cpu_berr_n, .cpu_vpa_n,
            .cpu_vma_n, .cpu_e, .cpu_ipl_n,
            .ram_req, .ram_we, .ram_be, .ram_addr, .ram_wdata, .ram_rdata, .rom_req, .rom_addr,
            .rom_rdata(cpu_memory), .exp_sel, .exp_ready, .exp_rdata, .exp_int2_n, .exp_int6_n(1'b1),
            .ide_cs_n(gayle_ide.cs_n), .ide_addr(gayle_ide.addr), .ide_rd(gayle_ide.rd), .ide_wr(gayle_ide.wr),
            .ide_wdata(gayle_ide.wdata), .ide_rdata, .ide_wait(1'b0), .ide_irq,
            .fd_connected({second_drive, 1'b1}), .fd_disk_in(drive_in), .fd_protect(drive_protect), .fd_raw(drive_raw), .fd_req(drive_req), .fd_we(drive_we),
            .fd_addr(drive_addr), .fd_wdata(drive_wdata), .fd_ack(drive_ack), .fd_rdata(drive_rdata),
            .fd_writing(drive_writing), .fd_led(),
            .rgb(rgb12), .hsync_n(), .vsync_n(), .csync_n(), .hblank(), .vblank(), .long_field(), .video_x, .video_y,
            .audio_l(audio_left), .audio_r(audio_right), .power_led(),
            .key_valid, .key_code, .key_up, .key_ready, .caps_led(), .joy0_n, .joy1_n, .fire0_n, .fire1_n,
            .mid_n(2'b11), .pot_pos(no_paddles),
            .ser_rxd(1'b1), .ser_dsr_n(1'b1), .ser_cts_n(1'b1), .ser_cd_n(1'b1), .ser_txd(), .ser_rts_n(),
            .ser_dtr_n(), .par_i(8'hFF), .par_o(), .par_oe(), .par_strobe_n(), .par_ack_n(1'b1), .par_busy(1'b1),
            .par_pout(1'b1), .par_sel(1'b1), .par_busy_o(), .par_pout_o(), .par_sel_o(),
            .dbg_owner(), .dbg_hpos(), .dbg_rga(), .dbg_rga_we(), .dbg_cdb());
        // The enables leave one clock between them, and the 68000's ADDR_REG needs two.
        m68000 cpu (
            .clk, .rst(cpu_reset), .clk_en_p(cpu_clk_en_p), .clk_en_n(cpu_clk_en_n), .addr(cpu_addr), .as_n(cpu_as_n),
            .uds_n(cpu_uds_n), .lds_n(cpu_lds_n), .rw(cpu_rw), .data_in(cpu_din), .data_out(cpu_dout), .data_oe(),
            .fc(cpu_fc), .dtack_n(cpu_dtack_n), .berr_n(cpu_berr_n), .vpa_n(cpu_vpa_n), .vma_n(cpu_vma_n), .e(cpu_e),
            .ipl_n(cpu_ipl_n), .br_n(1'b1), .bg_n(), .bgack_n(1'b1), .reset_in_n(cpu_reset_in_n),
            .halt_in_n(cpu_halt_in_n), .reset_out(cpu_reset_out), .halt_out(), .bus_oe());
        zorro expansion (
            .clk, .rst(expansion_reset), .phase, .fast_ram({2{present[0] && !GAYLE}}), .disk(present[0] && !GAYLE), .cpu_addr, .cpu_as_n,
            .cpu_uds_n, .cpu_lds_n, .cpu_rw, .cpu_dout, .exp_sel, .exp_ready, .exp_rdata, .exp_int2_n,
            .fast_req, .fast_we, .fast_be, .fast_addr, .fast_wdata, .fast_rdata(cpu_memory),
            .ide_cs_n(board_ide.cs_n), .ide_addr(board_ide.addr), .ide_rd(board_ide.rd), .ide_wr(board_ide.wr),
            .ide_wdata(board_ide.wdata), .ide_rdata, .ide_irq);
        // A 256 KiB Kickstart shows twice in the 512 KiB at F80000.
        amiga_sdram memory (
            .clk, .rst(!memory_reset_n), .phase, .ready(memory_ready), .park(!settled), .parked, .closed(memory_closed), .cke(sdram_cke),
            .ram_req(ram_req || memory_busy), .ram_we(ram_we || memory_busy), .ram_pair(memory_busy), .ram_be(ram_be | {2{memory_busy}}),
            .ram_addr(memory_busy ? clear_addr : RAM_BASE + {4'd0, ram_addr}), .ram_wdata(memory_busy ? '0 : ram_wdata), .ram_rdata,
            .cpu_req(rom_req || fast_req), .cpu_we(fast_req && fast_we), .cpu_be(fast_req ? fast_be : 2'b11),
            .cpu_addr(fast_req ? FAST_BASE + 25'(fast_addr) : ROM_BASE + {6'd0, rom_addr[19],
                rom_addr[18] && FIRMWARE_BYTES > 262144, rom_addr[17:1]}),
            .cpu_wdata(fast_wdata), .cpu_rdata(cpu_memory), .io_req, .io_be, .io_addr, .io_wdata, .io_ack,
            .cs_n(sdram_cs_n[0]), .ras_n(sdram_ras_n), .cas_n(sdram_cas_n), .we_n(sdram_we_n), .ba(sdram_ba),
            .dqm(sdram_dqm), .a(sdram_a), .dq_o(sdram_dq_o), .dq_oe(sdram_dq_oe), .dq_i(sdram_dq_i));
        assign sdram_cs_n[1] = 1'b1;
        assign sdram_clk = ~clk;
        assign {cd_fitted, save_busy} = '0;
        assign card_cleared = 1'b1;
        wire unused = &{1'b0, mem_clk, cpu_clk};
    end else begin : a1200
        logic [23:0] cpu_addr;
        logic        cpu_beyond;
        logic [31:0] cpu_din, cpu_dout;
        logic        cpu_as_n, cpu_rw, cpu_berr_n, cpu_avec_n;
        logic [1:0]  cpu_siz, cpu_dsack_n;
        logic        ram_req, ram_we, rom_req, rom_wait, exp_sel, exp_ready, fast_req, fast_we, memory_ack;
        logic [7:0]  ram_be;
        logic [20:3] ram_addr;
        logic [19:2] rom_addr;
        logic [63:0] ram_wdata, ram_rdata;
        logic [31:0] exp_rdata, fast_wdata, cpu_memory;
        logic [3:0]  fast_be;
        logic [22:2] fast_addr;
        logic        cd_disc, cd_read_start, cd_read_stop, cd_word_valid, cd_word_take, cd_read_error;
        logic [6:0]  cd_first, cd_last, cd_toc_track;
        logic [23:0] cd_toc_data;
        logic [19:0] cd_read_from;
        logic [31:0] cd_word;
        logic        nv_we, nv_idle, nv_changed;
        logic [9:0]  nv_addr;
        logic [7:0]  nv_wdata, nv_rdata;
        // The board's sound goes beside the machine's own.
        logic               sound_int_n;
        logic signed [15:0] machine_left, machine_right;
        if (!GFX) begin : no_sound
            assign sound_int_n = 1'b1;
            assign {audio_left, audio_right} = {machine_left, machine_right};
        end
        // The clock is the PLL's (model_clocks.py).
        a1200_machine #(.DRIVES(2), .CD32(CD32), .A4000(A4000), .PAL_HZ(28_373_016), .NTSC_HZ(28_645_833)) machine (
            .clk, .rst(machine_reset), .ntsc, .ext_rom(CD32 || EXT_ROM), .phase, .cpu_clk_en_p, .cpu_clk_en_n,
            .cpu_reset_in_n, .cpu_reset_out, .cpu_addr, .cpu_beyond, .cpu_as_n, .cpu_rw, .cpu_fc, .cpu_siz, .cpu_dout,
            .cpu_din, .cpu_dsack_n, .cpu_berr_n, .cpu_avec_n, .cpu_ipl_n,
            .ram_req, .ram_we, .ram_be, .ram_addr, .ram_wdata, .ram_rdata, .rom_req, .rom_addr,
            .rom_valid(rom_wait && memory_ack), .rom_rdata(cpu_memory), .exp_sel, .exp_ready, .exp_rdata,
            .exp_int2_n(1'b1), .exp_int6_n(sound_int_n), .ide_cs_n, .ide_addr, .ide_rd, .ide_wr, .ide_wdata, .ide_rdata,
            .ide_wait(1'b0), .ide_irq, .fd_connected({second_drive, !CD32}), .fd_disk_in(drive_in), .fd_protect(drive_protect), .fd_raw(drive_raw), .fd_req(drive_req),
            .fd_we(drive_we), .fd_addr(drive_addr), .fd_wdata(drive_wdata), .fd_ack(drive_ack), .fd_rdata(drive_rdata),
            .fd_writing(drive_writing), .fd_led(),
            .rgb, .hsync_n(), .vsync_n(), .csync_n(), .hblank(), .vblank(), .long_field(), .video_x, .video_y,
            .audio_l(machine_left), .audio_r(machine_right), .power_led(),
            .key_valid, .key_code, .key_up, .key_ready, .caps_led(), .joy0_n, .joy1_n, .fire0_n, .fire1_n,
            .mid_n(2'b11), .pot_pos(no_paddles),
            .cd_disc, .cd_first, .cd_last, .cd_toc_track, .cd_toc_data, .cd_read_start, .cd_read_stop, .cd_read_from,
            .cd_word_valid, .cd_word, .cd_word_take, .cd_read_error, .cd_led(),
            .nv_we, .nv_addr, .nv_wdata, .nv_rdata, .nv_idle, .nv_changed,
            .pad_fitted({1'b1, pad_in_port0}), .pad0, .pad1,
            .ser_rxd(1'b1), .ser_dsr_n(1'b1), .ser_cts_n(1'b1), .ser_cd_n(1'b1), .ser_txd(), .ser_rts_n(),
            .ser_dtr_n(), .par_i(8'hFF), .par_o(), .par_oe(), .par_strobe_n(), .par_ack_n(1'b1), .par_busy(1'b1),
            .par_pout(1'b1), .par_sel(1'b1), .par_busy_o(), .par_pout_o(), .par_sel_o(),
            .dbg_owner(), .dbg_hpos(), .dbg_rga(), .dbg_rga_we(), .dbg_cdb());
        logic [4:0]  slot_step;
        logic        slot_first, slot_first_we, slot_second, slot_second_we, slot_command, holds_second, own_still, own_go, own_oe;
        logic [31:0] in_words;
        logic [2:0]  own_command;
        logic [1:0]  own_ba, own_dqm;
        logic [12:0] own_a;
        logic [15:0] own_dq;
        if (FAST) begin : fast
            logic         mem_read, mem_write, mem_wrote;
            logic [25:5]  mem_addr;
            logic [1:0]   mem_first;
            logic [255:0] mem_wdata;
            logic [3:0]   mem_got;
            logic [63:0]  mem_rdata [4];
            logic         port_req, port_we, port_ack;
            logic [26:0]  port_addr;
            logic [1:0]   port_size;
            logic [31:0]  port_wdata, port_rdata;
            fast_card #(.EXT_ROM(EXT_ROM), .GFX(GFX)) card (
                .clk, .fast_clk(cpu_clk), .rst(cpu_reset), .memory_ready(card_cleared), .phase0(phase[0]),
                .board_reset_in_n(cpu_reset_in_n), .board_reset_out(cpu_reset_out),
                .board_addr(cpu_addr), .board_beyond(cpu_beyond), .board_as_n(cpu_as_n), .board_rw(cpu_rw), .board_fc(cpu_fc), .board_siz(cpu_siz),
                .board_dout(cpu_dout), .board_din(cpu_din), .board_dsack_n(cpu_dsack_n), .board_berr_n(cpu_berr_n), .board_ipl_n(cpu_ipl_n),
                .mem_read, .mem_write, .mem_addr, .mem_first, .mem_wdata, .mem_got, .mem_rdata, .mem_wrote,
                .gfx_req(port_req), .gfx_we(port_we), .gfx_addr(port_addr), .gfx_size(port_size), .gfx_wdata(port_wdata),
                .gfx_ack(port_ack), .gfx_rdata(port_rdata), .halted());
            if (GFX) begin : gfx
                logic         e_valid, e_read, e_take, answer, working;
                logic [26:4]  e_addr;
                logic [15:0]  e_be;
                logic [127:0] e_data, answer_data;
                (* preserve, dont_merge *) logic port_reset = 1'b1;
                always_ff @(posedge clk) port_reset <= !card_cleared;
                // The sound part's registers are a page of their own, from 07FE0000 on. The address is there a clock before the request.
                logic         for_sound, gfx_ack, sound_ack;
                logic [31:0]  gfx_rdata, sound_rdata;
                always_ff @(posedge cpu_clk) for_sound <= port_addr[26:16] == 11'h7FE;
                assign port_ack   = gfx_ack || sound_ack;
                assign port_rdata = for_sound ? sound_rdata : gfx_rdata;
                logic signed [15:0] sound_left, sound_right;
                board_sound sound (
                    .clk, .fast_clk(cpu_clk), .fast_rst(port_reset), .rst(expansion_reset), .req(port_req && for_sound), .we(port_we),
                    .addr(port_addr[4:2]), .wdata(port_wdata), .ack(sound_ack), .rdata(sound_rdata), .int_n(sound_int_n),
                    .left(sound_left), .right(sound_right));
                function automatic logic signed [15:0] add(input logic signed [15:0] a, input logic signed [15:0] b);
                    automatic logic signed [16:0] sum = 17'(a) + 17'(b);
                    return sum[16] == sum[15] ? sum[15:0] : {sum[16], {15{!sum[16]}}};
                endfunction
                always_ff @(posedge clk) begin
                    audio_left  <= add(machine_left, sound_left);
                    audio_right <= add(machine_right, sound_right);
                end
                gfx_port port (
                    .clk, .fast_clk(cpu_clk), .rst(port_reset), .req(port_req && !for_sound), .we(port_we), .addr(port_addr), .size(port_size),
                    .wdata(port_wdata), .ack(gfx_ack), .rdata(gfx_rdata), .e_valid, .e_read, .e_addr, .e_be, .e_data,
                    .e_take, .answer, .answer_data, .status({gfx_pictures, 14'd0, gfx_between}), .working);
                gfx_board board (
                    .clk, .reset_n(!cold_reset), .hold(gfx_hold), .board_off(expansion_reset), .e_valid, .e_read, .e_addr, .e_be,
                    .e_data, .e_take, .answer, .answer_data, .working, .show(gfx_show), .start(gfx_start), .stride(gfx_stride),
                    .changed(gfx_changed), .seen(gfx_seen), .m_address(gfx_address), .m_burstcount(gfx_burstcount),
                    .m_read(gfx_read), .m_write(gfx_write), .m_writedata(gfx_writedata), .m_byteenable(gfx_byteenable),
                    .m_waitrequest(gfx_waitrequest), .m_readdata(gfx_readdata), .m_readdatavalid(gfx_readdatavalid),
                    .m_writeresponsevalid(gfx_writeresponsevalid), .idle(gfx_idle));
            end else begin : no_gfx
                assign {port_ack, port_rdata} = '0;
                wire unused_port = &{1'b0, port_req, port_we, port_addr, port_size, port_wdata};
            end
            fast_card_sdram fast_memory (
                .clk3(mem_clk), .rst(!memory_reset_n), .start(memory_ready), .cleared(card_cleared),
                .mem_read, .mem_write, .mem_addr, .mem_first, .mem_wdata, .mem_got, .mem_rdata, .mem_wrote,
                .still(memory_closed), .stands(own_still), .slot_step, .slot_first, .slot_first_we, .slot_second, .slot_second_we, .slot_command, .holds_second,
                .own_go, .own_command, .own_ba, .own_dqm, .own_a, .own_oe, .own_dq, .in_words);
            assign {exp_sel, fast_req, fast_we, fast_be, fast_addr, fast_wdata} = '0;
            assign {exp_ready, exp_rdata} = '1;
            wire unused_card = &{1'b0, cpu_clk_en_p, cpu_clk_en_n, cpu_avec_n, expansion_reset};
        end else if (CARD) begin : card
            // The 68030 has the board's processor socket, and its fast RAM the second chip.
            logic        fast_read, fast_write, fast_hit, fast_taken;
            logic [25:2] line_addr;
            logic [3:0]  line_be, fast_valid;
            logic [31:0] line_wdata, fast_line [4];
            a1230_card #(.FPU(FPU), .A4000(A4000)) card (
                .clk, .cpu_clk, .rst(cpu_reset), .phase0(phase[0]), .board_reset_in_n(cpu_reset_in_n), .board_reset_out(cpu_reset_out),
                .board_addr(cpu_addr), .board_beyond(cpu_beyond), .board_as_n(cpu_as_n), .board_rw(cpu_rw), .board_fc(cpu_fc), .board_siz(cpu_siz),
                .board_dout(cpu_dout), .board_din(cpu_din), .board_dsack_n(cpu_dsack_n), .board_berr_n(cpu_berr_n), .board_ipl_n(cpu_ipl_n),
                .fast_read, .fast_write, .fast_addr(line_addr), .fast_be(line_be), .fast_wdata(line_wdata), .fast_hit,
                .fast_valid, .fast_line, .fast_taken, .halted());
            a1230_sdram fast_memory (
                .clk3(mem_clk), .rst(!memory_reset_n), .start(memory_ready), .cleared(card_cleared), .fast_read, .fast_write, .fast_addr(line_addr),
                .fast_be(line_be), .fast_wdata(line_wdata), .fast_hit, .fast_valid, .fast_line, .fast_taken,
                .still(memory_closed), .stands(own_still), .slot_step, .slot_first, .slot_first_we, .slot_second, .slot_second_we, .slot_command, .holds_second,
                .own_go, .own_command, .own_ba, .own_dqm, .own_a, .own_oe, .own_dq, .in_words);
            assign {exp_sel, fast_req, fast_we, fast_be, fast_addr, fast_wdata} = '0;
            assign {exp_ready, exp_rdata} = '1;
            wire unused_card = &{1'b0, cpu_clk_en_p, cpu_clk_en_n, cpu_avec_n, expansion_reset};
        end else begin : plain
            logic [31:0] addr;
            assign cpu_addr = addr[23:0];
            assign cpu_beyond = 1'b0;
            m68020 cpu (
                .clk, .rst(cpu_reset), .clk_en_p(cpu_clk_en_p), .clk_en_n(cpu_clk_en_n), .addr, .fc(cpu_fc),
                .siz(cpu_siz), .as_n(cpu_as_n), .ds_n(), .rw(cpu_rw), .rmc_n(), .data_in(cpu_din), .data_out(cpu_dout),
                .data_oe(), .dsack_n(cpu_dsack_n), .berr_n(cpu_berr_n), .avec_n(cpu_avec_n), .ipl_n(cpu_ipl_n), .br_n(1'b1),
                .bg_n(), .bus_oe(), .cdis_n(1'b1), .reset_in_n(cpu_reset_in_n), .halt_in_n(cpu_reset_in_n),
                .reset_out(cpu_reset_out), .halt_out());
            a1200_fast_ram trapdoor (
                .clk, .rst(expansion_reset), .size({2{present[0]}}), .cpu_addr, .cpu_as_n, .cpu_rw, .cpu_siz,
                .cpu_dout, .exp_sel, .exp_ready, .exp_rdata, .req(fast_req), .we(fast_we), .be(fast_be), .addr(fast_addr),
                .wdata(fast_wdata), .ack(memory_ack && !rom_wait), .rdata(cpu_memory));
            assign own_still = 1'b1;
            assign {holds_second, own_go, own_command, own_ba, own_dqm, own_a, own_oe, own_dq} = '0;
            assign card_cleared = 1'b1;
            wire unused_card = &{1'b0, addr[31:24], cpu_clk, slot_step, slot_first, slot_first_we, slot_second, slot_second_we, slot_command, in_words};
        end
        always_ff @(posedge clk)
            if (machine_reset || memory_ack) rom_wait <= 1'b0;
            else if (rom_req) rom_wait <= 1'b1;
        a1200_sdram #(.CARD(CARD)) memory (
            .clk, .clk3(mem_clk), .rst(!memory_reset_n), .phase, .ready(memory_ready), .park(!settled), .parked, .closed(memory_closed), .cke(sdram_cke),
            .ram_req(ram_req || memory_busy), .ram_we(ram_we || memory_busy), .ram_be(ram_be | {8{memory_busy}}),
            .ram_addr(memory_busy ? clear_addr[24:2] : RAM_BASE[24:2] + 23'(ram_addr)), .ram_wdata(memory_busy ? '0 : ram_wdata), .ram_rdata,
            .cpu_req(rom_wait || fast_req), .cpu_we(!rom_wait && fast_we), .cpu_be(fast_be),
            .cpu_addr(rom_wait ? ROM_BASE[24:1] + 24'(rom_addr) : FAST_BASE[24:1] + 24'(fast_addr)),
            .cpu_wdata(fast_wdata), .cpu_rdata(cpu_memory), .cpu_ack(memory_ack),
            .io_req, .io_be, .io_addr, .io_wdata, .io_ack,
            .slot_step, .slot_first, .slot_first_we, .slot_second, .slot_second_we, .slot_command, .in_words, .holds_second, .own_still,
            .own_go, .own_command, .own_ba, .own_dqm, .own_a, .own_oe, .own_dq,
            .cs_n(sdram_cs_n), .ras_n(sdram_ras_n), .cas_n(sdram_cas_n), .we_n(sdram_we_n), .ba(sdram_ba),
            .dqm(sdram_dqm), .a(sdram_a), .dq_o(sdram_dq_o), .dq_oe(sdram_dq_oe), .dq_i(sdram_dq_i));
        assign sdram_clk = ~mem_clk;
        if (CD32) begin : cd32
            logic cd_busy;
            // The CD's accesses to the window, and the save memory's.
            logic [1:0]         user_req, user_we, user_done;
            logic [1:0][27:4]   user_addr;
            logic [1:0][15:0]   user_be;
            logic [1:0][127:0]  user_wdata;
            amiga_cd_link link (
                .clk, .rst(!memory_reset_n), .ready(cd_fitted), .busy(cd_busy), .disc(cd_disc), .first_track(cd_first),
                .last_track(cd_last), .toc_track(cd_toc_track), .toc_data(cd_toc_data), .read_start(cd_read_start),
                .read_stop(cd_read_stop), .read_from(cd_read_from), .word_valid(cd_word_valid), .word(cd_word),
                .word_take(cd_word_take), .read_error(cd_read_error), .req(user_req[0]), .we(user_we[0]),
                .addr(user_addr[0]), .be(user_be[0]), .wdata(user_wdata[0]), .done(user_done[0]), .rdata(window_rdata));
            amiga_save_memory save_memory (
                .clk, .rst(!memory_reset_n), .held(machine_reset), .busy(save_busy), .nv_we, .nv_addr, .nv_wdata,
                .nv_rdata, .nv_idle, .nv_changed, .req(user_req[1]), .we(user_we[1]), .addr(user_addr[1]),
                .wdata(user_wdata[1]), .done(user_done[1]), .rdata(window_rdata));
            assign user_be[1] = '1;
            amiga_window_share share (
                .clk, .rst(!memory_reset_n), .user_req, .user_we, .user_addr, .user_be, .user_wdata, .user_done,
                .req(window_req), .we(window_we), .addr(window_addr), .be(window_be), .wdata(window_wdata),
                .done(window_done));
            amiga_cd_unit unit (
                .clk, .rst(!memory_reset_n), .request(storage_request && !for_model), .opcode(storage_opcode), .index(storage_index),
                .argument(storage_argument), .response_valid(disk_valid),
                .response_error(disk_error), .response_data(disk_data),
                .ready(cd_fitted), .busy(cd_busy));
        end else begin : no_cd
            assign cd_fitted = 1'b0;
            assign {cd_disc, cd_first, cd_last, cd_toc_data, cd_word_valid, cd_word, cd_read_error} = '0;
            assign {nv_we, nv_addr, nv_wdata, save_busy} = '0;
        end
    end

    amiga_input #(.CD32(CD32)) inputs (
        .clk, .rst(machine_reset), .keys(keyboard), .pads, .mouse_valid, .mouse_dx, .mouse_dy, .mouse_buttons,
        .key_valid, .key_up, .key_code, .key_ready, .joy0_n, .joy1_n, .fire0_n, .fire1_n,
        .pad_in_port0, .pad0, .pad1);
    amiga_picture picture (
        .clk, .rst(machine_reset), .ntsc, .phase0(phase[0]), .rgb, .video_x, .video_y,
        .line_we(cap_line_we), .line_y(cap_line_y), .line_beat(cap_line_beat), .line_data(cap_line_data),
        .frame_done(cap_frame_done), .frame_width(cap_frame_width), .frame_height(cap_frame_height),
        .frame_beats(cap_frame_beats));

    // Disks. A CD32 has only its CD, above. ----------------------------------------
    if (!CD32) begin : disk
        logic        hard_req, hard_we, hard_done, hard_error, hard_fenced, hard_busy, hard_written;
        logic [27:0] hard_lba;
        logic [7:0]  sector_addr;
        logic        sector_we;
        logic [15:0] sector_wdata, sector_rdata;
        logic [2:0]  verify, verify_done, frozen;
        logic        verify_ok;
        logic [31:0] sectors, crc [2];
        logic [15:0] cylinders;
        logic [4:0]  heads;
        logic [5:0]  spt;
        logic [1:0]  protect;
        ata_drive hard_disk (
            .clk, .rst(expansion_reset), .ide_cs_n, .ide_addr, .ide_rd, .ide_wr, .ide_wdata, .ide_rdata, .ide_irq, .led(),
            .present(present[0]), .sectors, .cylinders, .heads, .spt, .disk_req(hard_req), .disk_we(hard_we),
            .disk_lba(hard_lba), .disk_done(hard_done), .disk_error(hard_error), .buf_addr(sector_addr),
            .buf_we(sector_we), .buf_wdata(sector_wdata), .buf_rdata(sector_rdata), .frozen(frozen[0]),
            .fenced(hard_fenced));

        assign drive_in      = present[2:1];
        assign drive_protect = protect | frozen[2:1];
        amiga_disks disks (
            .clk, .rst(!memory_reset_n), .request(storage_request && !for_model), .opcode(storage_opcode), .index(storage_index),
            .argument(storage_argument), .response_valid(disk_valid),
            .response_error(disk_error), .response_data(disk_data), .held(exec_reset),
            .present, .sectors, .cylinders, .heads, .spt, .protect, .raw(drive_raw), .verify, .crc, .verify_done, .verify_ok, .frozen,
            .fenced({~drive_writing, hard_fenced}), .busy({drive_req & drive_we, hard_busy}),
            .written({drive_ack & drive_we, hard_written}));
        amiga_disk_link link (
            .clk, .rst(!memory_reset_n), .verify, .crc, .raw(drive_raw), .verify_done, .verify_ok, .hard_busy, .hard_written,
            .disk_req(hard_req), .disk_we(hard_we), .disk_lba(hard_lba), .disk_done(hard_done), .disk_error(hard_error),
            .buf_addr(sector_addr), .buf_we(sector_we), .buf_wdata(sector_wdata), .buf_rdata(sector_rdata),
            .drive_req, .drive_we, .drive_addr, .drive_wdata, .drive_ack, .drive_rdata,
            .req(window_req), .we(window_we), .addr(window_addr), .be(window_be), .wdata(window_wdata),
            .done(window_done), .rdata(window_rdata));
    end else begin : no_disk
        assign {present, drive_in, drive_protect, drive_raw, drive_ack, drive_rdata, ide_irq} = '0;
        assign ide_rdata = 16'h7FFF;
        wire unused_disk = &{1'b0, ide_rd, ide_wr, ide_cs_n, ide_addr, ide_wdata, drive_req, drive_we, drive_writing,
            drive_addr[0], drive_addr[1], drive_wdata[0], drive_wdata[1], expansion_reset};
    end
    wire unused_fitted = cd_fitted;
endmodule
