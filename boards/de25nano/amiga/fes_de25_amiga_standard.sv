// SPDX-License-Identifier: GPL-3.0-or-later
// The standard DE25-Nano Amiga 500: fes_amiga_core with everything the board
// puts around it.
//
//   clk_sys      100 MHz, the host's buses and the HDMI scanout's memory side
//   machine_clk  the Amiga, its SDRAM and the capture master
//   pixel_clk    74.25 MHz, HDMI
//
// The host's CPU draws the picture: finished frames and 48 kHz sound go to a
// window in its memory that it has granted, and it scales them for HDMI. HDMI
// itself comes from the scanout, which reads what the host has drawn. The disks
// are in the window too.
//
// The shell follows FES's other machines on this board, the Atari ST's
// (fes_de25_atari_st_standard.v) most of all. amiga-clocks.sdc names the
// registers that cross between the clocks, so they keep the names they have
// there.
//
// A model is one define: an A500, an A500+, an A600, an A1200, one with a 68030 card, a CD32, an A4000, one
// with the fast 680x0, or the AmigaNext. Each is a PAL and an NTSC machine: the host chooses, and
// amiga_standard.sv sets the PLL.
`ifdef FES_AMIGA_CD32
  `define FES_AMIGA_1200
`endif
`ifdef FES_AMIGA_NEXT
  `define FES_AMIGA_4000_FAST
`endif
`ifdef FES_AMIGA_4000_FAST
  `define FES_AMIGA_4000
`endif
`ifdef FES_AMIGA_4000
  `define FES_AMIGA_1200_030_FPU
`endif
`ifdef FES_AMIGA_1200_030_FPU
  `define FES_AMIGA_1200_030
`endif
`ifdef FES_AMIGA_1200_030
  `define FES_AMIGA_1200
`endif
module fes_de25_amiga_standard #(
    parameter [127:0] BUILD_ID = 128'd0,
    parameter int PLL_RETRY = 50_000, PLL_REST = 1000                 // amiga_standard's READY_RETRY and REST
) (
    input  logic         clk_sys, machine_clk, pixel_clk,
`ifdef FES_AMIGA_1200
    input  logic         sdram_mem_clk,       // three times machine_clk, for the SDRAM
`endif
`ifdef FES_AMIGA_1200_030
    input  logic         sdram_cpu_clk,       // twice machine_clk, for the 68030
`endif
    input  logic         reset_n, scanout_reset_n, pixel_reset_n, machine_reset_n,
    input  logic         video_ready, stream_ready, clock_fault,
    // The host's mailbox.
    input  logic [4:0]   computer_address,
    input  logic         computer_read, computer_write,
    input  logic [3:0]   computer_byteenable,
    input  logic [31:0]  computer_writedata,
    output logic [31:0]  computer_readdata,
    output logic         computer_readdatavalid, computer_writeresponsevalid, computer_waitrequest,
    output logic [1:0]   computer_response,
    // The scanout's registers and its memory master.
    input  logic [6:0]   scanout_address,
    input  logic         scanout_read, scanout_write,
    input  logic [3:0]   scanout_byteenable,
    input  logic [31:0]  scanout_writedata,
    output logic [31:0]  scanout_readdata,
    output logic         scanout_readdatavalid, scanout_writeresponsevalid, scanout_waitrequest,
    output logic [1:0]   scanout_response,
    output logic [31:0]  avm_address,
    output logic [6:0]   avm_burstcount,
    output logic         avm_read,
    output logic [15:0]  avm_byteenable,
    input  logic         avm_waitrequest,
    input  logic [127:0] avm_readdata,
    input  logic         avm_readdatavalid,
    input  logic [1:0]   avm_response,
    // The window in the host's memory (fes.fabric.de25-hps-window): its registers
    // on clk_sys and its master on machine_clk.
    input  logic [5:0]   window_address,
    input  logic         window_read, window_write,
    input  logic [3:0]   window_byteenable,
    input  logic [31:0]  window_writedata,
    output logic [31:0]  window_readdata,
    output logic         window_readdatavalid, window_writeresponsevalid, window_waitrequest,
    output logic [1:0]   window_response,
    output logic [31:0]  win_address,
    output logic [7:0]   win_burstcount,
    output logic         win_read, win_write,
    output logic [127:0] win_writedata,
    output logic [15:0]  win_byteenable,
    input  logic         win_waitrequest,
    input  logic [127:0] win_readdata,
    input  logic         win_readdatavalid,
    input  logic         win_writeresponsevalid,
    input  logic [1:0]   win_response,
    // HDMI and the sound serializer, which mutes while the machine is held.
    output logic [27:0]  video,
    output logic [23:0]  video_rgb,
    output logic         video_de, video_hs, video_vs,
    output logic signed [15:0] audio_left, audio_right,
    output logic         exec_reset,
    // The board's SDRAM: two chips. The machine uses the first and the 68030 card the second.
    output logic         dram_clk, dram_cke,
    output logic [12:0]  dram_addr,
    output logic [1:0]   dram_ba, dram_cs_n, dram_dqm,
    output logic         dram_ras_n, dram_cas_n, dram_we_n,
    input  logic [15:0]  dram_dq_i,
    output logic [15:0]  dram_dq_o,
    output logic         dram_dq_oe,
    // The machine's PLL, whose reconfiguration bus is on clk_sys.
    input  logic         pll_locked,
    output logic [8:0]   pll_address,
    output logic         pll_read, pll_write,
    output logic [7:0]   pll_writedata,
    input  logic [7:0]   pll_readdata,
    output logic         ui_active, display_faulted, display_quiesced
);
`ifdef FES_AMIGA_1200
    localparam bit AGA = 1'b1;
    wire mem_clk = sdram_mem_clk;
`else
    localparam bit AGA = 1'b0;
    localparam bit CD32 = 1'b0;
    wire mem_clk = 1'b0;
`endif
`ifdef FES_AMIGA_1200_030
    localparam bit CARD = 1'b1;
    wire cpu_clk = sdram_cpu_clk;
`else
    localparam bit CARD = 1'b0;
    wire cpu_clk = 1'b0;
`endif
`ifdef FES_AMIGA_1200_030_FPU
    localparam bit FPU = 1'b1;
`else
    localparam bit FPU = 1'b0;
`endif
`ifdef FES_AMIGA_4000
    localparam bit A4000 = 1'b1;
`else
    localparam bit A4000 = 1'b0;
`endif
`ifdef FES_AMIGA_4000_FAST
    localparam bit FAST = 1'b1;
`else
    localparam bit FAST = 1'b0;
`endif
`ifdef FES_AMIGA_NEXT
    localparam bit EXT_ROM = 1'b1;                                    // AROS has two ROMs
    localparam bit GFX = 1'b1;
`else
    localparam bit EXT_ROM = 1'b0;
    localparam bit GFX = 1'b0;
`endif
`ifdef FES_AMIGA_600
  `define FES_AMIGA_500PLUS
    localparam bit GAYLE = 1'b1;                                      // Kickstart 2.05
`else
    localparam bit GAYLE = 1'b0;
`endif
`ifdef FES_AMIGA_1200
    // Kickstart 3.0 or 3.1. The core knows the rest.
    localparam bit ECS = 1'b1, SLOW_RAM = 1'b0;
    localparam logic [1:0] CHIP_MASK = 2'b11;
  `ifdef FES_AMIGA_CD32
    localparam bit CD32 = 1'b1;                                       // and the extended ROM
    localparam int FIRMWARE_BYTES = 1048576;
  `else
    localparam bit CD32 = 1'b0;
    localparam int FIRMWARE_BYTES = EXT_ROM ? 1048576 : 524288;
  `endif
`elsif FES_AMIGA_500PLUS
    // Two ECS chips, 1 MiB of chip RAM and Kickstart 2.04.
    localparam bit ECS = 1'b1, SLOW_RAM = 1'b0;
    localparam logic [1:0] CHIP_MASK = 2'b01;
    localparam int FIRMWARE_BYTES = 524288;
`else
    // Kickstart 1.2 or 1.3.
    localparam bit ECS = 1'b0, SLOW_RAM = 1'b1;
    localparam logic [1:0] CHIP_MASK = 2'b00;
    localparam int FIRMWARE_BYTES = 262144;
`endif
    // Each standard's PLL dividers, {C3, C2, C1, C0, M, N} (model_clocks.py), and the sound's way to the host
    // at 48 kHz: machine clock * INC / MOD.
`ifdef FES_AMIGA_1200
    localparam logic [8:0]  PAL_C3 = FAST ? 9'd21 : CARD ? 9'd63 : 9'd0, NTSC_C3 = FAST ? 9'd16 : CARD ? 9'd48 : 9'd0;
    localparam logic [53:0] PAL_PLL  = {PAL_C3, 9'd42, 9'd291, 9'd126, 9'd143, 9'd2};
    localparam logic [53:0] NTSC_PLL = {NTSC_C3, 9'd32, 9'd224, 9'd96, 9'd55, 9'd1};
    localparam logic [15:0] PAL_INC = 16'd67, PAL_MOD = 16'd39604;          // 28.373016 MHz
    localparam logic [15:0] NTSC_INC = 16'd85, NTSC_MOD = 16'd50727;        // 28.645833 MHz
`else
    localparam logic [53:0] PAL_PLL  = {18'd0, 9'd231, 9'd100, 9'd227, 9'd4};
    localparam logic [53:0] NTSC_PLL = {18'd0, 9'd205, 9'd88, 9'd252, 9'd5};
    localparam logic [15:0] PAL_INC = 16'd48, PAL_MOD = 16'd28375;          // 28.375 MHz
    localparam logic [15:0] NTSC_INC = 16'd22, NTSC_MOD = 16'd13125;        // 28.636364 MHz
`endif

    // The host's side. ---------------------------------------------------------------
    logic [31:0] host_gpo, gpo, gpi, machine_gpo, machine_gpi;
    logic        transport_ready, transport_fault;
    (* preserve, dont_merge *) logic transport_ready_source = 1'b0;
    always_ff @(posedge clk_sys) transport_ready_source <= transport_ready;
    (* async_reg = "true", altera_attribute = "-name SYNCHRONIZER_IDENTIFICATION FORCED_IF_ASYNCHRONOUS" *)
    logic [1:0] transport_ready_sync = 2'b00;
    always_ff @(posedge machine_clk) transport_ready_sync <= {transport_ready_sync[0], transport_ready_source};

    (* preserve, dont_merge *) logic display_clock_fault = 1'b0;
    always_ff @(posedge clk_sys)
        if (clock_fault || transport_fault) display_clock_fault <= 1'b1;

    // The transport waits for the first picture clock, and no longer after that.
    logic video_initialized = 1'b0;
    (* preserve, dont_merge *) logic video_ready_source = 1'b0;
    always_ff @(posedge pixel_clk) begin
        if (!pixel_reset_n) video_initialized <= 1'b0;
        else if (video_ready) video_initialized <= 1'b1;
        video_ready_source <= pixel_reset_n && stream_ready && (video_initialized || video_ready);
    end

    fes_de25_computer_transport transport (
        .clk(clk_sys), .reset_n, .video_ready(video_ready_source),
        .address(computer_address), .read(computer_read), .write(computer_write),
        .byteenable(computer_byteenable), .writedata(computer_writedata), .readdata(computer_readdata),
        .readdatavalid(computer_readdatavalid), .writeresponsevalid(computer_writeresponsevalid),
        .response(computer_response), .waitrequest(computer_waitrequest), .gpo(host_gpo), .gpi, .transport_ready,
        .faulted(transport_fault));
    fes_gp_crossing gp_crossing (
        .transport_clk(clk_sys), .machine_clk, .gpo, .gpi, .machine_gpo, .machine_gpi);

    logic ntsc, settled, parked, disk_idle, gfx_idle, window_idle, p0_drained;
    amiga_standard #(.PAL(PAL_PLL), .NTSC(NTSC_PLL), .READY_RETRY(PLL_RETRY), .REST(PLL_REST)) standard (
        .clk_sys, .reset_n, .machine_clk, .machine_reset_n, .ntsc, .settled,
        .quiet(parked && window_idle && p0_drained && disk_idle && gfx_idle), .host_gpo, .gpo,
        .pll_locked, .pll_address, .pll_read, .pll_write, .pll_writedata, .pll_readdata);

    // The machine is held until the host has granted the window, and the window's
    // master as long as the machine is.
    logic        grant_valid, fault_clear, fault_no_grant, fault_outside, p0_reset;
    logic [31:0] grant_base;
    logic [2:0]  fault_port;
    logic        mailbox_exec_reset;
    logic [1:0]  restart_held;
    fes_de25_window_reset_hold #(.COPIES(2)) reset_hold (
        .clk(machine_clk), .machine_reset_n, .grant_valid, .execution_held(mailbox_exec_reset),
        .ports_held(p0_drained), .held(restart_held));
    wire window_hold     = mailbox_exec_reset || restart_held[0];
    wire core_reset_hold = !transport_ready_sync[1] || restart_held[1];

    // HDMI's progress, for the host's timing: a word per 16 lines and one at the
    // vertical sync, {frame, line}. -------------------------------------------------
    logic hdmi_vsync_toggle, hdmi_line16_toggle;
    (* preserve, noprune, async_reg = "true", altera_attribute = "-name SYNCHRONIZER_IDENTIFICATION FORCED_IF_ASYNCHRONOUS" *)
    logic [1:0] hdmi_vsync_sync = 2'b00;
    (* preserve, noprune, async_reg = "true", altera_attribute = "-name SYNCHRONIZER_IDENTIFICATION FORCED_IF_ASYNCHRONOUS" *)
    logic [1:0] hdmi_line16_sync = 2'b00;
    logic        hdmi_vsync_seen = 1'b0, hdmi_line16_seen = 1'b0, beacon_valid = 1'b0;
    logic [21:0] beacon_frame = '0;
    logic [9:0]  beacon_line = '0;
    wire hdmi_vsync  = hdmi_vsync_sync[1] != hdmi_vsync_seen;
    wire hdmi_line16 = hdmi_line16_sync[1] != hdmi_line16_seen;
    always_ff @(posedge machine_clk) begin
        hdmi_vsync_sync  <= {hdmi_vsync_sync[0], hdmi_vsync_toggle};
        hdmi_line16_sync <= {hdmi_line16_sync[0], hdmi_line16_toggle};
        hdmi_vsync_seen  <= hdmi_vsync_sync[1];
        hdmi_line16_seen <= hdmi_line16_sync[1];
        beacon_valid     <= hdmi_vsync || hdmi_line16;
        if (hdmi_vsync) begin
            beacon_line  <= 10'd725;
            beacon_frame <= beacon_frame + 22'd1;
        end else if (hdmi_line16) beacon_line <= beacon_line >= 10'd720 ? 10'd0 : beacon_line + 10'd16;
    end

    // MENU_CONTROL index 1: whether the host's CPU draws the whole screen. 0 gives the
    // screen back; 1, 3, 5 and 7 take it, the last two of them cropped to 4:3. The
    // display takes every other request. ---------------------------------------------
    localparam logic [6:0]  MENU_CONTROL = 7'h14;
    localparam logic [15:0] INVALID_ARGUMENT = 16'h0003, INVALID_STATE = 16'h0004;
    logic        display_request, response_valid, response_error;
    logic [6:0]  display_opcode;
    logic [7:0]  display_index;
    logic [15:0] display_argument, response_data;
    // Without this Quartus can clear it with display_request, which clears a register in the mailbox
    // in the other polarity (LNT-30023).
    (* altera_attribute = "-name ALLOW_SYNCH_CTRL_USAGE OFF" *) logic cpu_hdmi_valid = 1'b0;
    logic        cpu_hdmi_error = 1'b0;
    logic [15:0] cpu_hdmi_data = '0;
    (* preserve, noprune, dont_merge *) logic cpu_hdmi_owns_scanout = 1'b0;
    (* preserve, noprune, dont_merge *) logic cpu_hdmi_crop_960 = 1'b0;
    wire menu_control = display_request && display_opcode == MENU_CONTROL;
    wire cpu_hdmi     = menu_control && display_index == 8'd1;
    wire quiesce      = menu_control && display_index == 8'd0 && display_argument == 16'd0;
    wire takes        = (display_argument & ~16'd6) == 16'd1;
    always_ff @(posedge machine_clk or negedge machine_reset_n)
        if (!machine_reset_n) begin
            {cpu_hdmi_owns_scanout, cpu_hdmi_crop_960, cpu_hdmi_valid, cpu_hdmi_error} <= '0;
            cpu_hdmi_data <= '0;
        end else begin
            if (display_quiesced || quiesce) {cpu_hdmi_owns_scanout, cpu_hdmi_crop_960} <= '0;
            if (!display_request) cpu_hdmi_valid <= 1'b0;
            else if (cpu_hdmi && !cpu_hdmi_valid) begin
                cpu_hdmi_valid <= 1'b1;
                cpu_hdmi_error <= 1'b0;
                cpu_hdmi_data  <= '0;
                if (display_argument == 16'd0) {cpu_hdmi_owns_scanout, cpu_hdmi_crop_960} <= '0;
                else if (takes && !display_quiesced)
                    {cpu_hdmi_owns_scanout, cpu_hdmi_crop_960} <= {1'b1, display_argument[2]};
                else begin
                    cpu_hdmi_error <= 1'b1;
                    cpu_hdmi_data  <= takes ? INVALID_STATE : INVALID_ARGUMENT;
                end
            end
        end
    (* preserve, noprune, async_reg = "true", altera_attribute = "-name SYNCHRONIZER_IDENTIFICATION FORCED_IF_ASYNCHRONOUS" *)
    logic [1:0] cpu_hdmi_owns_sync = 2'b00;
    (* preserve, noprune, async_reg = "true", altera_attribute = "-name SYNCHRONIZER_IDENTIFICATION FORCED_IF_ASYNCHRONOUS" *)
    logic [1:0] cpu_hdmi_crop_sync = 2'b00;
    (* preserve, noprune *) logic crop_960_sys = 1'b0;
    always_ff @(posedge clk_sys) begin
        cpu_hdmi_owns_sync <= {cpu_hdmi_owns_sync[0], cpu_hdmi_owns_scanout};
        cpu_hdmi_crop_sync <= {cpu_hdmi_crop_sync[0], cpu_hdmi_crop_960};
        crop_960_sys <= scanout_reset_n && cpu_hdmi_crop_sync[1] && cpu_hdmi_owns_sync[1];
    end

    // The machine. -------------------------------------------------------------------
    logic         line_we, frame_done;
    logic [9:0]   line_y, frame_width, frame_height;
    logic [6:0]   line_beat, frame_beats;
    logic [127:0] line_data;
    logic         disk_req, disk_we, disk_done, save_busy;
    logic [27:4]  disk_addr;
    logic [15:0]  disk_be;
    logic [127:0] disk_wdata, disk_rdata;
    logic         gfx_read, gfx_write, gfx_waitrequest, gfx_readdatavalid, gfx_writeresponsevalid;
    logic         gfx_show, gfx_changed, gfx_seen;
    logic [26:4]  gfx_address;
    logic [6:0]   gfx_burstcount;
    logic [127:0] gfx_writedata;
    logic [15:0]  gfx_byteenable, gfx_stride;
    logic [26:0]  gfx_start;
    fes_amiga_core #(.BUILD_ID(BUILD_ID), .AGA(AGA), .CD32(CD32), .CARD(CARD), .FPU(FPU), .A4000(A4000), .FAST(FAST), .EXT_ROM(EXT_ROM), .GFX(GFX), .ECS(ECS), .GAYLE(GAYLE),
        .CHIP_MASK(CHIP_MASK), .SLOW_RAM(SLOW_RAM), .FIRMWARE_BYTES(FIRMWARE_BYTES)) core (
        .clk(machine_clk), .mem_clk, .cpu_clk, .cold_reset(!machine_reset_n), .reset_hold(core_reset_hold), .ntsc, .parked, .settled,
        .gpo(machine_gpo), .gpi(machine_gpi), .exec_reset(mailbox_exec_reset), .machine_held(exec_reset),
        .cap_line_we(line_we), .cap_line_y(line_y), .cap_line_beat(line_beat), .cap_line_data(line_data),
        .cap_frame_done(frame_done), .cap_frame_width(frame_width), .cap_frame_height(frame_height),
        .cap_frame_beats(frame_beats), .audio_left, .audio_right,
        .display_request, .display_opcode, .display_index, .display_argument,
        .display_response_valid(cpu_hdmi ? cpu_hdmi_valid : response_valid),
        .display_response_error(cpu_hdmi ? cpu_hdmi_error : response_error),
        .display_response_data(cpu_hdmi ? cpu_hdmi_data : response_data), .display_quiesced,
        .window_req(disk_req), .window_we(disk_we), .window_addr(disk_addr), .window_be(disk_be),
        .window_wdata(disk_wdata), .window_done(disk_done), .window_rdata(disk_rdata), .save_busy,
        .gfx_hold(window_hold), .gfx_idle, .gfx_address, .gfx_burstcount, .gfx_read, .gfx_write, .gfx_writedata,
        .gfx_byteenable, .gfx_waitrequest, .gfx_readdatavalid, .gfx_writeresponsevalid, .gfx_readdata(win_readdata),
        .gfx_show, .gfx_changed, .gfx_start, .gfx_stride, .gfx_seen, .gfx_between(beacon_line >= 10'd720),
        .gfx_pictures(beacon_frame[15:0]),
        .sdram_clk(dram_clk), .sdram_cke(dram_cke), .sdram_cs_n(dram_cs_n), .sdram_ras_n(dram_ras_n),
        .sdram_cas_n(dram_cas_n), .sdram_we_n(dram_we_n), .sdram_ba(dram_ba), .sdram_dqm(dram_dqm),
        .sdram_a(dram_addr), .sdram_dq_o(dram_dq_o), .sdram_dq_oe(dram_dq_oe), .sdram_dq_i(dram_dq_i));

    // Picture and sound to the window. -----------------------------------------------
    logic [63:0]  clocks = '0;
    always_ff @(posedge machine_clk) clocks <= clocks + 64'd1;

    logic [27:0]  own_address, raw_address, p0_address;
    logic [7:0]   own_burstcount, raw_burstcount, p0_burstcount;
    logic         own_write, own_waitrequest, raw_write, raw_waitrequest, p0_write, p0_waitrequest;
    logic [127:0] own_writedata, raw_writedata, p0_writedata;
    logic [15:0]  own_byteenable, raw_byteenable, p0_byteenable;
    logic [31:0]  cap_address;
    logic [7:0]   cap_burstcount;
    logic         cap_write, cap_waitrequest, cap_writeresponsevalid;
    logic [127:0] cap_writedata;
    logic [15:0]  cap_byteenable;
    // Three slots of 2 MiB from 10 MiB, lines 1600 bytes apart, RGB565 ("FV56").
    fes_de25_raw_capture_dyn #(
        .CAPTURE_BASE(28'h000_A0000), .SLOT_WORDS(28'h000_20000), .STRIDE_WORDS(16'd100), .PALETTE_WORDS(7'd0),
        .LINE_BEAT_BITS(7), .META_BITS(2), .FORMAT_MAGIC(32'h36355646)
    ) raw_capture (
        .clk(machine_clk), .reset(p0_reset), .line_we, .line_y, .line_beat, .line_data, .frame_done,
        .frame_width, .frame_height, .frame_beats, .frame_interlaced(1'b0), .frame_field(1'b0),
        .frame_meta(2'b00), .active_meta(), .pal_beat(),
        .pal_data(128'd0), .beacon_valid, .beacon_word({beacon_frame, beacon_line}), .clocks,
        .avm_address(own_address), .avm_burstcount(own_burstcount), .avm_write(own_write),
        .avm_writedata(own_writedata), .avm_byteenable(own_byteenable), .avm_waitrequest(own_waitrequest));
    // The Amiga's picture, or the graphics board's.
    if (GFX) begin : with_gfx
        amiga_screen screen (
            .clk(machine_clk), .reset(p0_reset), .show(gfx_show), .start(gfx_start), .stride(gfx_stride),
            .changed(gfx_changed), .seen(gfx_seen), .vsync(hdmi_vsync), .clocks, .s_address(own_address),
            .s_burstcount(own_burstcount), .s_write(own_write), .s_writedata(own_writedata),
            .s_byteenable(own_byteenable), .s_waitrequest(own_waitrequest), .m_address(raw_address),
            .m_burstcount(raw_burstcount), .m_write(raw_write), .m_writedata(raw_writedata),
            .m_byteenable(raw_byteenable), .m_waitrequest(raw_waitrequest));
    end else begin : without_gfx
        assign {raw_address, raw_burstcount, raw_write, raw_writedata, raw_byteenable} =
               {own_address, own_burstcount, own_write, own_writedata, own_byteenable};
        assign own_waitrequest = raw_waitrequest;
        assign gfx_seen = 1'b0;
        wire unused_gfx = &{1'b0, gfx_show, gfx_changed, gfx_start, gfx_stride};
    end
    fes_de25_pcm_capture_rates #(
        .BASE_WORD(28'h010_0500), .SAMPLE_ACC_INC(PAL_INC), .SAMPLE_ACC_MOD(PAL_MOD), .ALT_ACC_INC(NTSC_INC), .ALT_ACC_MOD(NTSC_MOD)
    ) pcm_capture (
        .alt_rate(ntsc),
        .clk(machine_clk), .reset(p0_reset), .clocks, .left_sample(audio_left), .right_sample(audio_right),
        .s_address(raw_address), .s_burstcount(raw_burstcount), .s_write(raw_write), .s_writedata(raw_writedata),
        .s_byteenable(raw_byteenable), .s_waitrequest(raw_waitrequest),
        .m_address(p0_address), .m_burstcount(p0_burstcount), .m_write(p0_write), .m_writedata(p0_writedata),
        .m_byteenable(p0_byteenable), .m_waitrequest(p0_waitrequest));
    fes_de25_hps_window_capture window (
        .reset_n(machine_reset_n), .hold(window_hold), .grant_valid, .grant_base, .fault_clear, .fault_port,
        .fault_no_grant, .fault_outside, .p0_clk(machine_clk), .p0_reset, .p0_drained, .p0_address, .p0_burstcount,
        .p0_waitrequest, .p0_write, .p0_writedata, .p0_byteenable, .win_address(cap_address), .win_burstcount(cap_burstcount),
        .win_read(), .win_write(cap_write), .win_writedata(cap_writedata), .win_byteenable(cap_byteenable),
        .win_waitrequest(cap_waitrequest), .win_writeresponsevalid(cap_writeresponsevalid), .window_idle);
    amiga_window window_master (
        .clk(machine_clk), .reset_n(machine_reset_n), .grant_valid, .grant_base, .cap_address, .cap_burstcount,
        .cap_write, .cap_writedata, .cap_byteenable, .cap_waitrequest, .cap_writeresponsevalid,
        // A disk may want something while the PLL is retuned. It waits.
        .req(disk_req && settled), .we(disk_we), .addr(disk_addr), .be(disk_be), .wdata(disk_wdata), .done(disk_done),
        .rdata(disk_rdata), .idle(disk_idle), .gfx_address, .gfx_burstcount, .gfx_read, .gfx_write, .gfx_writedata,
        .gfx_byteenable, .gfx_waitrequest, .gfx_readdatavalid, .gfx_writeresponsevalid, .win_address, .win_burstcount, .win_read, .win_write, .win_writedata,
        .win_byteenable, .win_waitrequest, .win_readdata, .win_readdatavalid, .win_writeresponsevalid);
    fes_de25_hps_window_control window_control (
        .clk_sys, .reset_n, .address(window_address), .read(window_read), .write(window_write),
        .byteenable(window_byteenable), .writedata(window_writedata), .readdata(window_readdata),
        .readdatavalid(window_readdatavalid), .writeresponsevalid(window_writeresponsevalid),
        .response(window_response), .waitrequest(window_waitrequest), .machine_clk, .machine_reset_n, .grant_valid,
        .grant_base, .fault_clear, .machine_drained(window_idle && p0_drained && disk_idle && gfx_idle && !save_busy), .machine_held(window_hold),
        .fault_port, .fault_no_grant, .fault_outside);

    // HDMI: 4:3 in the middle of 1280 x 720. -----------------------------------------
    fes_de25_min_session_display #(
        .BUILD_ID(BUILD_ID), .PICTURE_LEFT(16'd160), .PICTURE_TOP(16'd0), .PICTURE_WIDTH(16'd960),
        .PICTURE_HEIGHT(16'd720), .COMPLETE_FRAME_ACK(1'b0)
    ) display (
        .machine_clk, .clk_sys, .reset_n(scanout_reset_n), .pixel_clk, .pixel_reset_n,
        .exec_reset(mailbox_exec_reset), .clock_fault(display_clock_fault), .display_ready(video_ready),
        .stream_ready, .crop_960(crop_960_sys), .request(display_request && !cpu_hdmi), .opcode(display_opcode),
        .index(display_index), .argument(display_argument), .response_valid, .response_error, .response_data,
        .quiesced_sys(display_quiesced), .video, .video_rgb, .video_de, .video_hs, .video_vs, .hdmi_vsync_toggle,
        .hdmi_line16_toggle, .ui_active, .locked(), .faulted(display_faulted),
        .address(scanout_address), .read(scanout_read), .write(scanout_write), .byteenable(scanout_byteenable),
        .writedata(scanout_writedata), .readdata(scanout_readdata), .readdatavalid(scanout_readdatavalid),
        .writeresponsevalid(scanout_writeresponsevalid), .response(scanout_response),
        .waitrequest(scanout_waitrequest), .avm_address, .avm_burstcount, .avm_read, .avm_byteenable,
        .avm_waitrequest, .avm_readdata, .avm_readdatavalid, .avm_response);

    wire unused = &{1'b0, win_response};
endmodule
