// SPDX-License-Identifier: GPL-3.0-or-later
`include "fes_computer.vh"
// The Amiga behind fes.computer 1.0 with fes.fabric.firmware-upload: the
// machine and its 68000, their memories in one SDRAM chip, the host's mailbox,
// keyboard, mouse and pads, and the picture and sound for the board wrapper,
// which owns the clocks, the host's bus and HDMI.
//
// Everything runs on the machine's clock, 28.375 MHz PAL or 28.636 MHz NTSC,
// the SDRAM included, so memory slots and chip bus slots stand still against
// each other.
//
// ECS fits the chips of an A500+. CHIP_MASK is Agnus's: 0 for 512 KiB of chip RAM,
// 1 for 1 MiB and 3 for 2 MiB. FIRMWARE_BYTES is the size of the Kickstart that the
// host uploads, 256 or 512 KiB.
//
// FLOPPY = 1 puts the host's media unit 0 in DF0 as an ADF of 901,120 bytes.
// fes.computer has no interface for an Amiga disk yet, so it borrows the Atari
// ST one and is for simulation only: a package must not claim that interface.
module fes_amiga_core
    import amiga_board_pkg::*;
#(
    parameter [127:0] BUILD_ID = 128'd0,
    parameter bit NTSC = 1'b0,
    parameter bit ECS = 1'b0,
    parameter logic [1:0] CHIP_MASK = 2'b00,
    parameter bit SLOW_RAM = 1'b1,
    parameter int FIRMWARE_BYTES = 262144,
    parameter bit FLOPPY = 1'b0
) (
    input  logic         clk,
    // cold_reset sets the SDRAM up again; reset_hold holds the machine.
    input  logic         cold_reset, reset_hold,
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

    output logic         sdram_clk, sdram_cke, sdram_cs_n, sdram_ras_n, sdram_cas_n, sdram_we_n,
    output logic [1:0]   sdram_ba, sdram_dqm,
    output logic [12:0]  sdram_a,
    output logic [15:0]  sdram_dq_o,
    output logic         sdram_dq_oe,
    input  logic [15:0]  sdram_dq_i
);
    localparam logic [31:0] ADF_BYTES = 32'd901120;          // 80 cylinders, 2 sides, 11 sectors

    // Host. ------------------------------------------------------------------------
    logic [31:0] mailbox_gpo, mailbox_gpi;
    logic [18:0] firmware_addr;
    logic [15:0] firmware_data;
    logic [1:0]  firmware_enable;
    logic        firmware_ready;
    fes_firmware_upload #(.AW(19), .BYTES(FIRMWARE_BYTES)) firmware (
        .clk, .gpo, .gpi, .mailbox_gpo, .mailbox_gpi, .exec_reset, .ready(),
        .write_addr(firmware_addr), .write_data(firmware_data), .write_enable(firmware_enable),
        .write_ready(firmware_ready));

    logic [143:0] keyboard;
    logic [15:0]  pads;
    logic         mouse_valid;
    logic signed [15:0] mouse_dx, mouse_dy;
    logic [1:0]   mouse_buttons, media_enable, unit0_state;
    logic [19:0]  media_addr, copy_addr;
    logic [15:0]  media_data;
    logic         media_ready, media_busy, media_changed, media_frozen, copy_req, copy_ready;
    logic [7:0]   copy_data;
    fes_computer_mailbox_core #(
        .ENABLE_KEYBOARD(1), .ENABLE_PORTS(1), .ENABLE_AUDIO(1), .ENABLE_MOUSE(1),
        .ENABLE_ATARI_ST_FLOPPY(FLOPPY), .ENABLE_ATARI_ST_FLOPPY_WRITE(FLOPPY),
        .ENABLE_MEDIA_BACKPRESSURE(1), .MEDIA_AW(20), .ENABLE_SESSION_DISPLAY(1), .ENABLE_HPS_DDR_WINDOW(1),
        .UNIT0_MIN(ADF_BYTES), .UNIT0_MAX(ADF_BYTES)
    ) gp_mailbox (
        .clk, .gpo(mailbox_gpo), .build_id(BUILD_ID), .gpi(mailbox_gpi), .exec_reset,
        .keyboard_rows(keyboard), .controller_buttons(pads),
        .mouse_valid, .mouse_dx, .mouse_dy, .mouse_buttons, .mouse_ready(1'b1),
        .media_write_addr(media_addr), .media_write_data(media_data), .media_write_enable(media_enable),
        .media_write_unit(), .media_write_ready(media_ready), .media_write_busy(media_busy), .media_changed,
        .media_reset(1'b0), .media_frozen, .media_read_req(copy_req), .media_read_addr(copy_addr),
        .media_read_ready(copy_ready), .media_read_data(copy_data),
        .save_ready(1'b0), .save_busy(1'b0), .save_size(15'd0),
        .unit0_state, .unit0_size(), .unit1_state(), .unit1_size(),
        .display_request, .display_opcode, .display_index, .display_argument,
        .display_response_valid, .display_response_error, .display_response_data, .display_quiesced,
        .storage_request(), .storage_opcode(), .storage_index(), .storage_argument(),
        .storage_response_valid(1'b0), .storage_response_error(1'b0), .storage_response_data(16'd0),
        .execution_accepted());

    // Resets. ----------------------------------------------------------------------
    // The machine PLL is held in reset with cold_reset, so the clock may stand
    // still: it asserts at once and is released on the clock. The machine and the
    // processor have a register each, to keep the reset's reach short; build.py lets
    // Quartus make copies of machine_reset.
    (* preserve, dont_merge *) logic memory_reset_n = 1'b0;
    always_ff @(posedge clk or posedge cold_reset)
        if (cold_reset) memory_reset_n <= 1'b0;
        else            memory_reset_n <= 1'b1;
    logic memory_ready;
    logic machine_reset = 1'b1;
    (* preserve, dont_merge *) logic cpu_reset = 1'b1;
    wire hold = exec_reset || reset_hold || !memory_reset_n || !memory_ready;
    always_ff @(posedge clk) {machine_reset, cpu_reset} <= {2{hold}};
    assign machine_held = machine_reset;

    // Machine and processor. -------------------------------------------------------
    logic [2:0]  phase, cpu_fc, cpu_ipl_n;
    logic        cpu_clk_en_p, cpu_clk_en_n, cpu_reset_in_n, cpu_halt_in_n, cpu_reset_out;
    logic [23:1] cpu_addr;
    logic        cpu_as_n, cpu_uds_n, cpu_lds_n, cpu_rw, cpu_dtack_n, cpu_berr_n, cpu_vpa_n, cpu_vma_n, cpu_e;
    logic [15:0] cpu_din, cpu_dout;
    logic        ram_req, ram_we, rom_req;
    logic [1:0]  ram_be;
    logic [21:1] ram_addr;
    logic [19:1] rom_addr;
    logic [15:0] ram_wdata, ram_rdata, rom_rdata;
    logic        drive_req, drive_we, drive_ack;
    logic [18:0] drive_addr [1];
    logic [15:0] drive_wdata [1], drive_rdata;
    logic [11:0] rgb;
    logic [9:0]  video_x;
    logic [10:0] video_y;
    logic        key_valid, key_up, key_ready;
    logic [6:0]  key_code;
    logic [3:0]  joy0_n, joy1_n;
    logic [1:0]  fire0_n, fire1_n;
    logic [7:0]  no_paddles [4];
    always_comb for (int i = 0; i < 4; i++) no_paddles[i] = 8'hFF;
    localparam amiga_pkg::chipset_t CHIPS = ECS ? amiga_pkg::ECS : amiga_pkg::OCS;
    a500_machine machine (
        .clk, .rst(machine_reset), .ntsc(NTSC), .agnus_type(CHIPS), .denise_type(CHIPS), .chip_mask(CHIP_MASK), .slow_ram(SLOW_RAM), .ext_rom(1'b0), .phase,
        .cpu_clk_en_p, .cpu_clk_en_n, .cpu_reset_in_n, .cpu_halt_in_n, .cpu_reset_out, .cpu_addr, .cpu_as_n,
        .cpu_uds_n, .cpu_lds_n, .cpu_rw, .cpu_fc, .cpu_dout, .cpu_din, .cpu_dtack_n, .cpu_berr_n, .cpu_vpa_n,
        .cpu_vma_n, .cpu_e, .cpu_ipl_n,
        .ram_req, .ram_we, .ram_be, .ram_addr, .ram_wdata, .ram_rdata, .rom_req, .rom_addr, .rom_rdata,
        .exp_sel(1'b0), .exp_ready(1'b0), .exp_rdata(16'h0000), .exp_int2_n(1'b1), .exp_int6_n(1'b1),
        .fd_disk_in(FLOPPY && unit0_state == 2'(`FES_COMPUTER_MEDIA_STATE_READY)), .fd_protect(media_frozen),
        .fd_req(drive_req), .fd_we(drive_we), .fd_addr(drive_addr), .fd_wdata(drive_wdata), .fd_ack(drive_ack),
        .fd_rdata(drive_rdata), .fd_written(), .fd_led(),
        .rgb, .hsync_n(), .vsync_n(), .csync_n(), .hblank(), .vblank(), .long_field(), .video_x, .video_y,
        .audio_l(audio_left), .audio_r(audio_right), .power_led(),
        .key_valid, .key_code, .key_up, .key_ready, .caps_led(), .joy0_n, .joy1_n, .fire0_n, .fire1_n,
        .mid_n(2'b11), .pot_pos(no_paddles),
        .ser_rxd(1'b1), .ser_dsr_n(1'b1), .ser_cts_n(1'b1), .ser_cd_n(1'b1), .ser_txd(), .ser_rts_n(),
        .ser_dtr_n(), .par_i(8'hFF), .par_o(), .par_oe(), .par_strobe_n(), .par_ack_n(1'b1), .par_busy(1'b1),
        .par_pout(1'b1), .par_sel(1'b1), .par_busy_o(), .par_pout_o(), .par_sel_o(),
        .dbg_owner(), .dbg_hpos(), .dbg_rga(), .dbg_rga_we(), .dbg_cdb());
    m68000 cpu (
        .clk, .rst(cpu_reset), .clk_en_p(cpu_clk_en_p), .clk_en_n(cpu_clk_en_n), .addr(cpu_addr), .as_n(cpu_as_n),
        .uds_n(cpu_uds_n), .lds_n(cpu_lds_n), .rw(cpu_rw), .data_in(cpu_din), .data_out(cpu_dout), .data_oe(),
        .fc(cpu_fc), .dtack_n(cpu_dtack_n), .berr_n(cpu_berr_n), .vpa_n(cpu_vpa_n), .vma_n(cpu_vma_n), .e(cpu_e),
        .ipl_n(cpu_ipl_n), .br_n(1'b1), .bg_n(), .bgack_n(1'b1), .reset_in_n(cpu_reset_in_n),
        .halt_in_n(cpu_halt_in_n), .reset_out(cpu_reset_out), .halt_out(), .bus_oe());
    amiga_input inputs (
        .clk, .rst(machine_reset), .keys(keyboard), .pads, .mouse_valid, .mouse_dx, .mouse_dy, .mouse_buttons,
        .key_valid, .key_up, .key_code, .key_ready, .joy0_n, .joy1_n, .fire0_n, .fire1_n);
    amiga_picture #(.NTSC(NTSC)) picture (
        .clk, .rst(machine_reset), .phase0(phase[0]), .rgb, .video_x, .video_y,
        .line_we(cap_line_we), .line_y(cap_line_y), .line_beat(cap_line_beat), .line_data(cap_line_data),
        .frame_done(cap_frame_done), .frame_width(cap_frame_width), .frame_height(cap_frame_height),
        .frame_beats(cap_frame_beats));

    // The host may take a copy of a disk that the Amiga has written, once no word
    // has been written for 2.3 ms. A track's sectors follow each other within
    // 1 ms, so a copy never holds half a track.
    logic [15:0] written_ago;
    assign media_changed = drive_ack && drive_we;
    assign media_busy    = written_ago != '1;
    always_ff @(posedge clk)
        if (machine_reset)      written_ago <= '1;
        else if (media_changed) written_ago <= '0;
        else if (media_busy)    written_ago <= written_ago + 16'd1;

    // Memory. ----------------------------------------------------------------------
    logic        io_req, io_we, io_ack;
    logic [1:0]  io_be;
    logic [24:0] io_addr;
    logic [15:0] io_wdata, io_rdata;
    amiga_store store (
        .clk, .rst(!memory_reset_n), .firmware_addr, .firmware_data, .firmware_enable, .firmware_ready,
        .media_addr, .media_data, .media_enable, .media_ready, .copy_req, .copy_addr, .copy_ready, .copy_data,
        .drive_req, .drive_we, .drive_addr(drive_addr[0]), .drive_wdata(drive_wdata[0]), .drive_ack, .drive_rdata,
        .req(io_req), .we(io_we), .be(io_be), .addr(io_addr), .wdata(io_wdata), .ack(io_ack), .rdata(io_rdata));
    // A 256 KiB Kickstart shows twice in the 512 KiB at F80000.
    amiga_sdram memory (
        .clk, .rst(!memory_reset_n), .phase, .ready(memory_ready),
        .ram_req, .ram_we, .ram_be, .ram_addr(RAM_BASE + {4'd0, ram_addr}), .ram_wdata, .ram_rdata,
        .rom_req, .rom_addr(ROM_BASE + {6'd0, rom_addr[19], rom_addr[18] && FIRMWARE_BYTES > 262144, rom_addr[17:1]}), .rom_rdata,
        .io_req, .io_we, .io_be, .io_addr, .io_wdata, .io_ack, .io_rdata,
        .cs_n(sdram_cs_n), .ras_n(sdram_ras_n), .cas_n(sdram_cas_n), .we_n(sdram_we_n), .ba(sdram_ba),
        .dqm(sdram_dqm), .a(sdram_a), .dq_o(sdram_dq_o), .dq_oe(sdram_dq_oe), .dq_i(sdram_dq_i));
    assign sdram_clk = ~clk;
    assign sdram_cke = 1'b1;
endmodule
