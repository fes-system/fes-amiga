// SPDX-License-Identifier: GPL-3.0-or-later
// Agnus, OCS and ECS, and its AGA successor Alice: beam, DMA slot arbitration, address generation, Copper,
// blitter. Pointers have the 20 bits of the largest ECS Agnus; chip_mask cuts them
// down to what a machine has.
//
// Slot owners, in order of priority:
//   refresh   the last slot of the line, 1, 3 and 5 (slot 1 carries the line
//             strobe for Denise)
//   disk      7, 9, B
//   audio     D, F, 11, 13
//   bitplanes as DDFSTRT/DDFSTOP place them; they displace sprites
//   sprites   15 + 4n and 17 + 4n
//   Copper    every second slot
//   blitter   any slot
//   CPU       any slot nobody else took
module agnus
    import amiga_pkg::*;
(
    input  logic        clk, rst,
    input  logic [2:0]  phase,
    input  logic        ntsc,         // how the chip is strapped
    input  chipset_t    chipset,      // constant
    input  logic [20:19] chip_mask,   // chip RAM: 00 512 KiB, 01 1 MiB, 11 2 MiB
    // CPU side, from Gary: a cycle for chip RAM, slow RAM or custom registers
    // that was pending at the end of the previous slot.
    input  logic        cpu_req,
    input  logic        cpu_is_reg,
    input  logic        cpu_we,
    input  logic [1:0]  cpu_be,
    input  logic [21:1] cpu_addr,     // bit 21 selects slow RAM
    output logic        cpu_grant,    // phase 1 to the next phase 0
    input  logic        dmal,         // Paula's requests, see paula.sv
    // Chip bus.
    output rga_t        rga,
    output logic        rga_we,       // the register on rga is written this slot
    output logic        rga_dma,      // rga was driven by a DMA channel
    output logic        mem_req,      // one clock, phase 1
    output logic        mem_cyc, mem_we,
    output logic [1:0]  mem_be,
    output logic [21:1] mem_addr,
    output logic [15:0] blt_dout,
    output logic [1:0]  mem_words,    // words that this slot fetches at once, less one: 0, 1 or 3 (AGA)
    output logic        blt_drive,    // the slot's data comes from the blitter
    output logic        dsk_take,     // Paula puts out its next word (one clock, before the slot's data)
    output logic        dsk_drive,    // that word is on the bus
    input  logic [15:0] cdb,
    output logic [15:0] reg_dout,
    // Status.
    output logic [7:0]  hpos,
    output logic [10:0] vpos,
    output logic        int_vertb, int_blit,
    output logic        dma_aud_dsk_en, output logic [4:0] dmacon_low,
    output logic        hsync_n, vsync_n, csync_n, hblank, vblank, lof,
    output logic        line_start, frame_start,
    output logic [3:0]  slot_owner    // for debug and tests
);
    logic rga_we_raw;
    typedef enum logic [3:0] {
        O_FREE, O_REFRESH, O_DISK, O_AUDIO, O_BPL, O_SPR, O_COP, O_BLT, O_CPU, O_BLOCK
    } owner_t;

    wire ecs     = chipset >= ECS;
    wire aga     = chipset >= AGA;
    wire phase0  = phase == 3'd0;
    wire cck_end = phase == 3'd7;

    // DMACON and display-fetch registers.
    logic [10:0] dmacon;
    logic [15:0] bplcon0, bpl1mod, bpl2mod, fmode;
    logic [7:0]  ddfstrt, ddfstop;
    logic [7:0]  diw_v0, diw_v1;
    logic [10:0] diw_high;             // DIWHIGH: V10-V8 of the stop, then of the start
    logic        diw_high_on;
    logic        reg_commit;
    assign reg_commit = rga_we;
    wire dmaen = dmacon[9];
    assign dma_aud_dsk_en = dmaen;
    assign dmacon_low     = dmacon[4:0];
    wire lace = bplcon0[2], ersy = bplcon0[1];

    logic line_end, last_line, vblank_last, lol, slip, harddis, blit_busy, blit_zero;
    logic [7:0]  last_slot;
    logic [15:0] vposr, vhposr;
    agnus_beam beam (.clk, .rst, .cck_end, .ntsc, .chipset, .rga, .reg_we(reg_commit), .cdb, .lace, .ersy,
        .hpos, .last_slot, .vpos, .lof, .lol, .slip, .harddis, .line_end, .last_line, .vposr, .vhposr,
        .vblank, .vblank_last, .vsync_n, .hsync_n, .csync_n, .hblank);

    assign line_start  = phase0 && hpos == 0;
    assign frame_start = line_start && vpos == 0;
    assign int_vertb   = frame_start;

    // Writes on their way into Agnus. In slot s + n, wr_*[n] is the write that
    // was on the bus in slot s. Several registers take their value late, by this
    // many slots.
    localparam int BPLEN_DELAY   = 4;      // DMACON's switch for bitplane DMA
    localparam int BPLCON0_DELAY = 4;      // resolution and number of planes
    localparam int DIW_DELAY     = 5;      // DIWSTRT and DIWSTOP, vertically
    localparam int MOD_DELAY     = 2;      // BPL1MOD and BPL2MOD
    rga_t        wr_rga  [0:4];
    logic [15:0] wr_data [0:4];
    logic [4:0]  wr_en;
    logic [4:1]  wr_en_q;
    assign wr_en = {wr_en_q, rga_we};
    assign wr_rga[0] = rga;
    assign wr_data[0] = cdb;
    always_ff @(posedge clk)
        if (rst) wr_en_q <= '0;
        else if (cck_end) begin
            wr_en_q <= wr_en[3:0];
            for (int i = 1; i <= 4; i++) begin wr_rga[i] <= wr_rga[i-1]; wr_data[i] <= wr_data[i-1]; end
        end
    logic [4:1] bplen_q;
    wire cop_e0 = slip && hpos == 8'hE0;
    // Copper DMA switched off in slot t still has slot t + 1, sprite DMA t + 2
    // as well. Switched on, the first slot is t + 4 at the earliest for both.
    // For the Copper, slots E0 and E1 of a 227-slot line are one (see below).
    logic [3:0] cop_en;
    logic [2:0] spr_en;
    always_ff @(posedge clk)
        if (rst) begin bplen_q <= '0; cop_en <= '0; spr_en <= '0; end
        else if (cck_end) begin
            bplen_q <= {bplen_q[3:1], dmaen && dmacon[8]};
            if (!cop_e0) cop_en <= {cop_en[2:0], dmaen && dmacon[7]};
            spr_en  <= {spr_en[1:0], dmaen && dmacon[5]};
        end
    wire [4:0] bplen_d = {bplen_q, dmaen && dmacon[8]};

    // Slot charts. ------------------------------------------------------------
    // Paula asks for a slot four slots ahead, with two bits (see paula.sv).
    logic       dmal_q, ask_first, ask_first_q;
    logic [1:0] ask [2];
    assign ask_first = ask[1][1];
    always_ff @(posedge clk)
        if (rst) begin dmal_q <= 1'b0; ask_first_q <= 1'b0; ask[0] <= '0; ask[1] <= '0; end
        else if (cck_end) begin
            dmal_q <= dmal; ask_first_q <= ask_first;
            if (hpos[0]) begin ask[0] <= {dmal_q, dmal}; ask[1] <= ask[0]; end
        end

    wire refresh = hpos == 8'd1 || hpos == 8'd3 || hpos == 8'd5 || line_end;
    wire disk  = hpos[0] && hpos >= 8'h07 && hpos <= 8'h0B && ask[1][0];
    wire audio = hpos[0] && hpos >= 8'h0D && hpos <= 8'h13 && ask[1][0];
    wire [7:0] aud_off = hpos - 8'h0D;
    wire [1:0] aud_ch  = aud_off[2:1];

    // Bitplanes. Fetches run in units of eight slots. A unit that starts at or
    // after DDFSTOP is the last one, and adds the modulos. The sequencer is
    // worked out one slot ahead, because the sprites need to know that early.
    //
    // Alice reads one, two or four words per slot (FMODE), so a plane needs a slot
    // less often. A fetch that lasts for more than eight slots makes the unit that
    // long. Its planes take the first eight of them, which puts the picture in the
    // place that DDFSTRT 38 gives it on every Amiga.
    logic       ddf_run, ddf_stop_seen, ddf_last, ddf_open, vdiw;
    logic [4:0] ddf_cnt;
    wire shres = bplcon0[6] && ecs;     // wins over HIRES
    wire hires = bplcon0[15] && !shres;
    wire [3:0] bpu = {bplcon0[4] && aga, bplcon0[4] && aga ? 3'd0 : bplcon0[14:12]};
    wire [1:0] bpl_wide = !aga ? 2'd0 : ^fmode[1:0] ? 2'd1 : {2{fmode[0]}};      // words per fetch, less one
    wire [1:0] spr_wide = !aga ? 2'd0 : ^fmode[3:2] ? 2'd1 : {2{fmode[2]}};
    wire bpl_dma = bplen_d[ecs ? BPLEN_DELAY-2 : BPLEN_DELAY-1] && vdiw;
    wire [7:0] hpos_next = line_end ? 8'd0 : hpos + 8'd1;
    // Both registers take a new value five slots after the write. In the slot
    // before that neither the old nor the new DDFSTRT matches.
    wire ddfstrt_wr = wr_en[3] && wr_rga[3] == R_DDFSTRT;
    wire ddfstop_wr = wr_en[3] && wr_rga[3] == R_DDFSTOP;
    wire unit_last = ddf_cnt == 0 ? ddf_stop_seen : ddf_last;
    // Slots until a plane is fetched again: 2, 4, 8, 16 or 32, as a power of two.
    wire [2:0] fetch_log = (shres ? 3'd1 : hires ? 3'd2 : 3'd3) + {1'b0, bpl_wide[1], bpl_wide == 2'd1};
    wire [4:0] unit_mask = fetch_log == 3'd5 ? 5'h1F : fetch_log == 3'd4 ? 5'h0F : 5'h07;
    wire unit_ends = (ddf_cnt & unit_mask) == unit_mask;
    // The last unit is over once its planes are read. That is a guess, but if it went on
    // for 32 slots it would run into the next line, with settings that programs do use.
    wire ddf_ends  = ddf_run && ddf_cnt[2:0] == 3'd7 && unit_last;
    // A fetch can start once slot 18 has gone by since the last one ended. When
    // DDFSTRT lies before 18 that is true in every second line only.
    // ECS compares one bit more of both registers.
    wire strt_hit = hpos_next == {ddfstrt[7:2], ddfstrt[1] && ecs, 1'b0} && !ddfstrt_wr;
    wire stop_hit = hpos_next == {ddfstop[7:2], ddfstop[1] && ecs, 1'b0};
    // ECS has a latch that DDFSTRT sets, DDFSTOP clears, and the end of a line
    // leaves alone. If both registers match at once it is set. A fetch begins as
    // the latch is set, or at slot 18 if it is set already: a DDFSTOP that never
    // comes fills the next line from there (vAmigaTS hwstop1 to hwstop8, single1 to
    // single5). It may also begin later, when its DMA is switched on, until a stop.
    // If both registers match while the latch is set, a fetch that runs ends and one
    // that does not run begins (photo: vAmigaTS reenable1).
    //
    // A line that had no DMA and no DDFSTOP leaves its fixed stop behind. The next
    // fetch that begins when its DMA is switched on finds it, and ends after two
    // units (photo: vAmigaTS onoff1). One that DDFSTRT begins, with its DMA on, is as long
    // as ever: AROS has empty lines with both registers 0 right above its screen.
    logic ddf_latch, ddf_win, ddf_left;
    // ECS sees its DMA enable a slot earlier than OCS, and begins a fetch in an even
    // slot only. The slot itself needs the enable to be a slot older still, so a fetch
    // that the Copper starts by writing DMACON loses its first slot, which is plane 4's
    // in high resolution (photos: vAmigaTS bplen3, bploncop1, bploncpu1, bplon1h).
    logic [1:0] ddf_dma;
    wire [7:0] ddf_first = harddis ? 8'd0 : 8'h18;
    wire ddf_inside  = harddis || (hpos_next >= 8'h18 && hpos_next < 8'hD8);
    wire ddf_win_now = ddf_win || (ddf_inside && (strt_hit && (!ddf_latch || stop_hit) ||
                                   hpos_next == ddf_first && (ddf_latch && !stop_hit || strt_hit)));
    wire ddf_start = ecs ? ddf_win_now && !ddf_ends && !hpos_next[0] :
                     strt_hit && (hpos_next == 8'h18 || (ddf_open && !ddf_ends));
    // Losing its DMA enable ends the fetch for this line, with ECS until it is back.
    wire ddf_run_next = bpl_dma && ((ddf_run && !ddf_ends) || ddf_start);
    // The bitplane that a slot of a unit belongs to: 1..8, 0 for none. When a plane
    // comes round every four slots there is only time for four, and five or more
    // fetch none. Every two slots there is time for two. With OCS and ECS seven planes
    // in low resolution fetch four.
    function automatic logic [3:0] plane_of(input logic [4:0] cnt, input logic [2:0] every, input logic [3:0] n, input logic all8);
        logic [3:0] p, limit;
        limit = every == 3'd1 ? (n > 4'd2 ? 4'd0 : n) : every == 3'd2 ? (n > 4'd4 ? 4'd0 : n) :
                n == 4'd7 && !all8 ? 4'd4 : n;
        if (every == 3'd1) p = cnt[0] ? 4'd1 : 4'd2;
        else if (every == 3'd2)
            case (cnt[1:0]) 2'd0: p = 4'd4; 2'd1: p = 4'd2; 2'd2: p = 4'd3; default: p = 4'd1; endcase
        else if (cnt[4:3] != 0) p = 4'd0;
        else
            case (cnt[2:0])
                3'd0: p = 4'd8; 3'd1: p = 4'd4; 3'd2: p = 4'd6; 3'd3: p = 4'd2;
                3'd4: p = 4'd7; 3'd5: p = 4'd3; 3'd6: p = 4'd5; default: p = 4'd1;
            endcase
        return p > limit ? 4'd0 : p;
    endfunction
    wire [4:0] ddf_cnt_next = ddf_run && !unit_ends && !ddf_ends ? ddf_cnt + 5'd1 : 5'd0;
    wire [3:0] bpl_plane    = plane_of(ddf_cnt, fetch_log, bpu, aga);
    wire       bpl_next     = ddf_run_next && (!ecs || ddf_dma[0]) && plane_of(ddf_cnt_next, fetch_log, bpu, aga) != 0;
    wire [2:0] bpl_i        = 3'(bpl_plane - 4'd1);
    wire bpl = ddf_run && (!ecs || ddf_dma[1]) && bpl_plane != 0;
    wire bpl_mod_now = unit_last && (fetch_log == 3'd1 ? ddf_cnt[2:1] == 2'd3 : fetch_log != 3'd2 || ddf_cnt[2]);
    // BSCAN2 gives every second line the other modulo, instead of every second plane.
    wire bpl_mod_2   = fmode[14] && aga ? vpos[0] != diw_v0[0] : bpl_i[0];

    always_ff @(posedge clk)
        if (rst) begin
            {ddf_run, ddf_stop_seen, ddf_last, ddf_open, ddf_latch, ddf_win, ddf_left, vdiw} <= '0; ddf_cnt <= '0; ddf_dma <= '0;
        end else begin
            // The vertical window compares all the time, not once per line. A
            // window that is still open closes with the last line of the frame.
            if (phase0) begin
                if (last_line) vdiw <= 1'b0;
                if (vpos == {diw_high_on ? diw_high[2:0] : 3'd0, diw_v0}) vdiw <= 1'b1;
                if (vpos == {diw_high_on ? diw_high[10:8] : {2'd0, ~diw_v1[7]}, diw_v1}) vdiw <= 1'b0;
            end
            if (cck_end) begin                  // the end of the line stops nothing
                ddf_run  <= ddf_run_next;
                ddf_dma  <= {ddf_dma[0], bpl_dma};
                ddf_cnt  <= ddf_cnt_next;
                ddf_last <= unit_last;
                // A stop in the slot that starts the fetch is not seen. One that
                // was seen stays on record until a fetch runs to its end.
                if (ddf_ends) ddf_stop_seen <= 1'b0;
                else if (ddf_run && (stop_hit || (hpos_next == 8'hD8 && !harddis) || ddf_left)) ddf_stop_seen <= 1'b1;
                if (ddf_run || ddf_run_next && !ddf_win) ddf_left <= 1'b0;
                else if (ddf_win && hpos_next == 8'hD8 && !harddis && !stop_hit) ddf_left <= 1'b1;
                if (strt_hit) ddf_latch <= 1'b1; else if (stop_hit) ddf_latch <= 1'b0;
                ddf_win <= ecs && ddf_win_now && !ddf_ends && !line_end && ddf_inside &&
                           (ddf_run || !stop_hit || strt_hit);
                if (hpos_next == 8'h18) ddf_open <= 1'b1;
                else if (ddf_ends) ddf_open <= 1'b0;
            end
        end

    // Sprites. The vertical comparators work all the time: VSTART switches the
    // data fetch on and VSTOP switches it off. In the line of VSTOP, and in the
    // last line of the vertical blank, the sprite loads its control words. A
    // write to POS or CTL reaches the comparators three slots later.
    logic [9:0] spr_v0 [8], spr_v1 [8];
    logic [7:0] spr_on, spr_on_now, spr_double;
    always_comb
        for (int i = 0; i < 8; i++)
            spr_on_now[i] = vpos[9:0] != spr_v1[i] && (spr_on[i] || vpos[9:0] == spr_v0[i]);
    wire [7:0] spr_off = hpos - 8'h15;
    wire [2:0] spr_n   = spr_off[4:2];
    wire       spr_slot = spr_off < 8'd32 && !spr_off[0];
    wire       spr_second = spr_off[1];
    wire       spr_stop = vpos[9:0] == spr_v1[spr_n];
    // In the slot in which a write to CTL arrives, a sprite at its VSTOP still
    // fetches, but the word ends up in DATA or DATB: the control register keeps
    // what was written (vAmigaTS interfere1, interfere1b, sprdma20).
    wire       spr_late = wr_en[3] && wr_rga[3] == {R_SPR0POS[8:6], spr_n, 2'd1};
    wire       spr_ctl  = vblank_last || (spr_stop && !spr_late);
    // With SSCAN2 the top bit of the horizontal position shows every line of a sprite
    // twice: it fetches in every second line, and Lisa keeps the data.
    wire       spr_repeat = aga && fmode[15] && spr_double[spr_n] && !spr_ctl && vpos[0] != spr_v0[spr_n][0];
    // Bitplane DMA locks the sprites out as soon as its first unit is one slot
    // away, also from the slots that it leaves idle. With ECS the sprite still gets
    // that last slot (photos of both: vAmigaTS blocked4).
    wire       spr_turn = spr_slot && !spr_repeat && !(ecs ? ddf_run : ddf_run_next) && (!vblank || vblank_last) &&
                          (vblank_last || spr_stop || spr_on_now[spr_n]);
    wire       spr      = spr_turn && (&spr_en[2:1]);
    // Three slots after sprite DMA was switched off a sprite still keeps its
    // slot, but nothing is fetched (photos: vAmigaTS sprdiscop1, sprdiscop2).
    wire       spr_lost = spr_turn && spr_en[2] && !spr_en[1];

    // Copper and blitter. -----------------------------------------------------
    logic cop_active, cop_fetch, cop_no_wait, cop_busy, blt_run, blt_need_slot, blt_need_bus, blt_mem_we, blt_doff;
    rga_t cop_dest, blt_dest;
    logic [20:1] cop_pc, blt_addr;
    owner_t owner, owner_q;
    logic   cop_step, cop_step_q, cop_lost_q, blt_step, blt_step_q, blt_mem_q;

    // The Copper's slots are the even ones. A line of 227 slots would put two
    // of them side by side at its end, so there the pattern slips by one: E0
    // is refused, and E1 and then slot 0 follow. A refused fetch still keeps
    // everybody else out of E0.
    wire cop_turn = slip && hpos[7:5] == 3'd7 ? hpos == 8'hE1 : !hpos[0];

    // The Copper settles its steps three slots ahead. One that is still under way
    // when the DMA goes off is taken without the bus, if nobody else has the
    // slot, and the word is lost. Around either change a step does not happen if
    // a bitplane slot follows it (photo: vAmigaTS dmatoggle1).
    wire cop_on   = &cop_en[2:0] && (cop_en[3] || !bpl_next);
    wire cop_lost = cop_en[2] && !cop_en[0] && cop_turn && !bpl_next && owner == O_FREE;

    agnus_copper copper (.clk, .rst, .chipset, .cck_end, .enable(cop_on), .hpos, .last_slot, .vpos(vpos[7:0]),
        .restart(line_end && last_line), .turn(cop_turn), .blit_busy(cop_busy), .rga, .reg_we(reg_commit), .cdb,
        .active(cop_active), .fetch(cop_fetch),  .no_wait(cop_no_wait), .step(cop_step_q), .lost(cop_lost_q), .dest(cop_dest), .pc(cop_pc));

    agnus_blitter blitter (.clk, .rst, .chipset, .phase0, .cck_end, .enable(dmaen && dmacon[6]),
        .rga, .reg_we(reg_commit), .cdb, .run(blt_run), .need_slot(blt_need_slot), .need_bus(blt_need_bus), .step(blt_step_q),
        .dest(blt_dest), .mem_we(blt_mem_we), .doff(blt_doff), .addr(blt_addr), .dout(blt_dout),
        .busy(blit_busy), .cop_busy, .zero(blit_zero), .done(int_blit));

    // Arbitration, in phase 0. ------------------------------------------------
    // With BLTPRI clear, a CPU that has gone without a slot three times holds
    // the blitter up, idle steps included, until it gets one. It does not
    // matter who took the three slots, but the count only runs while BLTPRI
    // is clear.
    logic [1:0] cpu_denied;
    wire fixed_dma = refresh | disk | audio | bpl | spr | spr_lost;
    assign cop_step = cop_active && (cop_no_wait ? cop_turn || cop_e0 : cop_turn && !fixed_dma);
    wire blt_yield = cpu_req && cpu_denied == 2'd3;
    always_comb begin
        blt_step = blt_run && !blt_need_slot;
        if      (refresh) owner = O_REFRESH;
        else if (disk)    owner = O_DISK;
        else if (audio)   owner = O_AUDIO;
        else if (bpl)     owner = O_BPL;
        else if (spr)     owner = O_SPR;
        else if (spr_lost) owner = O_BLOCK;
        else if (cop_step && cop_fetch) owner = O_COP;     // no fixed DMA here
        else if (cop_active && cop_fetch && cop_e0) owner = O_BLOCK;
        else if (blt_run && blt_need_bus && !blt_yield) begin owner = O_BLT; blt_step = 1'b1; end
        else begin
            // An idle blitter step goes by while the CPU may use the slot.
            blt_step = blt_run && (!blt_need_slot || !blt_need_bus && !blt_yield);
            owner = cpu_req ? O_CPU : O_FREE;
        end
    end

    // Address generation. -----------------------------------------------------
    logic [20:1] bplpt [8], sprpt [8], audpt [4], audlc [4], dskpt;
    rga_t        next_rga;
    logic        next_mem, next_memw, next_regw;
    logic [21:1] next_addr;
    logic [1:0]  next_words;
    always_comb begin
        next_rga = R_NONE; next_mem = 1'b0; next_memw = 1'b0; next_regw = 1'b0; next_words = 2'd0;
        next_addr = {1'b0, cop_pc};
        case (owner)
            O_REFRESH: if (hpos == 8'd1) begin
                next_regw = 1'b1;
                next_rga = !vblank ? R_STRHOR : (vpos < 11'd9) ? R_STREQU : R_STRVBL;
            end else if (hpos == 8'd3 && lol) begin
                next_regw = 1'b1; next_rga = R_STRLONG;
            end
            O_DISK: begin
                next_mem = 1'b1; next_memw = !ask_first; next_addr = {1'b0, dskpt};
                next_rga = ask_first ? R_DSKDAT : R_DSKDATR; next_regw = ask_first;
            end
            O_AUDIO: begin
                next_mem = 1'b1; next_addr = {1'b0, audpt[aud_ch]}; next_regw = 1'b1;
                next_rga = R_AUD0 + {3'd0, aud_ch, 3'd5};
            end
            O_BPL: begin
                next_mem = 1'b1; next_addr = {1'b0, bplpt[bpl_i][20:3], bplpt[bpl_i][2:1] & ~bpl_wide}; next_words = bpl_wide; next_regw = 1'b1;
                next_rga = R_BPL1DAT + {5'd0, bpl_i};
            end
            O_SPR: begin
                next_mem = 1'b1; next_addr = {1'b0, sprpt[spr_n][20:3], sprpt[spr_n][2:1] & ~spr_wide}; next_words = spr_wide; next_regw = 1'b1;
                next_rga = R_SPR0POS + {3'd0, spr_n, !spr_ctl, spr_second};
            end
            O_COP: begin
                next_mem = 1'b1; next_rga = cop_dest; next_regw = cop_dest != R_COPINS;
            end
            O_BLT: begin
                next_mem = 1'b1; next_memw = blt_mem_we; next_addr = {1'b0, blt_addr};
                next_rga = blt_dest; next_regw = !blt_mem_we;
            end
            O_CPU: begin
                next_mem = !cpu_is_reg; next_memw = cpu_we && !cpu_is_reg;
                next_addr = cpu_addr;
                // The chips see no direction on the register bus: reading a
                // write-only register writes whatever the data bus still holds.
                if (cpu_is_reg) begin
                    next_rga = cpu_addr[8:1]; next_regw = cpu_we || cpu_addr[8:1] >= R_DSKPTH;
                end
            end
            default: ;
        endcase
    end

    always_ff @(posedge clk) begin
        mem_req <= 1'b0;
        if (rst) begin
            owner_q <= O_FREE; rga <= R_NONE; rga_we_raw <= 1'b0; rga_dma <= 1'b0;
            {mem_cyc, mem_we, cop_step_q, cop_lost_q, blt_step_q, blt_mem_q} <= '0; mem_be <= '0; mem_addr <= '0; mem_words <= '0;
            cpu_denied <= '0;
        end else if (phase0) begin
            owner_q  <= owner;
            rga      <= next_rga; rga_we_raw <= next_regw;
            rga_dma  <= owner != O_CPU;
            mem_req  <= next_mem; mem_cyc <= next_mem; mem_we <= next_memw;
            mem_be   <= owner == O_CPU ? cpu_be : 2'b11;
            mem_words <= next_words;
            mem_addr <= next_addr & {1'b1, chip_mask, 18'h3FFFF};
            cop_step_q <= cop_step || cop_lost;
            cop_lost_q <= cop_lost;
            blt_step_q <= blt_step;
            blt_mem_q  <= owner == O_BLT && blt_mem_we;
            if (!cpu_req || owner == O_CPU || dmacon[10]) cpu_denied <= '0;
            else if (cpu_denied != 2'd3) cpu_denied <= cpu_denied + 2'd1;
        end
    end
    assign rga_we    = rga_we_raw & cck_end;
    assign cpu_grant = owner_q == O_CPU;
    // DOFF leaves the D cycles in place, but nothing drives the bus: memory gets what is on it.
    assign blt_drive = blt_mem_q && !blt_doff;
    assign dsk_take  = phase0 && disk && !ask_first;
    assign dsk_drive = owner_q == O_DISK && !ask_first_q;
    assign slot_owner = owner_q;

    // Pointer updates and register writes, at the end of the slot. ------------
    function automatic logic [20:1] sext(input logic [15:0] m);
        return {{5{m[15]}}, m[15:1]};
    endfunction
    wire [7:0] ro = {rga[8:2], 1'b0};
    always_ff @(posedge clk) begin
        if (rst) begin
            dmacon <= '0; bplcon0 <= '0; bpl1mod <= '0; bpl2mod <= '0; fmode <= '0;
            ddfstrt <= '0; ddfstop <= '0; diw_v0 <= '0; diw_v1 <= '0; diw_high <= '0; diw_high_on <= 1'b0;
            spr_on <= '0; spr_double <= '0; dskpt <= '0;
            for (int i = 0; i < 8; i++) bplpt[i] <= '0;
            for (int i = 0; i < 8; i++) begin sprpt[i] <= '0; spr_v0[i] <= '0; spr_v1[i] <= '0; end
            for (int i = 0; i < 4; i++) begin audpt[i] <= '0; audlc[i] <= '0; end
        end else if (cck_end) begin
            // A pointer takes a new value one slot after the write. A fetch
            // through the same pointer in that slot wins and the write is lost.
            if (wr_en[1]) begin
                for (int i = 0; i < 8; i++) if ((i < 6 || aga) && wr_rga[1][8:2] == R_BPL1PTH[8:2] + 7'(i)) begin
                    if (wr_rga[1][1]) bplpt[i][15:1] <= wr_data[1][15:1];
                    else bplpt[i][20:16] <= wr_data[1][4:0];
                end
                for (int i = 0; i < 8; i++) if (wr_rga[1][8:2] == (R_SPR0PTH[8:2] + 7'(i))) begin
                    if (wr_rga[1][1]) sprpt[i][15:1] <= wr_data[1][15:1];
                    else sprpt[i][20:16] <= wr_data[1][4:0];
                end
                if (wr_rga[1] == R_DSKPTH) dskpt[20:16] <= wr_data[1][4:0];
                if (wr_rga[1] == R_DSKPTL) dskpt[15:1]  <= wr_data[1][15:1];
            end
            case (owner_q)
                O_DISK:  dskpt <= dskpt + 20'd1;
                O_AUDIO: audpt[aud_ch] <= ask_first_q ? audlc[aud_ch] : audpt[aud_ch] + 20'd1;
                O_BPL:   bplpt[bpl_i] <= bplpt[bpl_i] + 20'(bpl_wide) + 20'd1 +
                             (bpl_mod_now ? sext(bpl_mod_2 ? bpl2mod : bpl1mod) : 20'd0);
                O_SPR:   sprpt[spr_n] <= sprpt[spr_n] + 20'(spr_wide) + 20'd1;
                default: ;
            endcase
            spr_on <= vblank ? '0 : spr_on_now;
            if (wr_en[2])
                for (int i = 0; i < 8; i++) begin
                    if (wr_rga[2] == (R_SPR0POS + 8'(4 * i))) begin spr_v0[i][7:0] <= wr_data[2][15:8]; spr_double[i] <= wr_data[2][7]; end
                    if (wr_rga[2] == (R_SPR0POS + 8'(4 * i + 1))) begin
                        spr_v1[i] <= {wr_data[2][5] && ecs, wr_data[2][1], wr_data[2][15:8]};
                        spr_v0[i][9:8] <= {wr_data[2][6] && ecs, wr_data[2][2]};
                    end
                end
            if (wr_en[BPLCON0_DELAY-1] && wr_rga[BPLCON0_DELAY-1] == R_BPLCON0) bplcon0 <= wr_data[BPLCON0_DELAY-1];
            if (wr_en[MOD_DELAY-1]) begin
                if (wr_rga[MOD_DELAY-1] == R_BPL1MOD) bpl1mod <= wr_data[MOD_DELAY-1];
                if (wr_rga[MOD_DELAY-1] == R_BPL2MOD) bpl2mod <= wr_data[MOD_DELAY-1];
            end
            if (wr_en[DIW_DELAY-1]) begin
                // Writing either of the old registers puts DIWHIGH out of force for both edges. A photo of
                // an A500+ shows it for the horizontal bits in Denise (vAmigaTS diwswitch1).
                if (wr_rga[DIW_DELAY-1] == R_DIWSTRT) begin diw_v0 <= wr_data[DIW_DELAY-1][15:8]; diw_high_on <= 1'b0; end
                if (wr_rga[DIW_DELAY-1] == R_DIWSTOP) begin diw_v1 <= wr_data[DIW_DELAY-1][15:8]; diw_high_on <= 1'b0; end
                if (wr_rga[DIW_DELAY-1] == R_DIWHIGH && ecs) begin diw_high <= wr_data[DIW_DELAY-1][10:0]; diw_high_on <= 1'b1; end
            end
            if (wr_en[BPLCON0_DELAY-1] && wr_rga[BPLCON0_DELAY-1] == R_FMODE && aga) fmode <= wr_data[BPLCON0_DELAY-1];
            if (ddfstrt_wr) ddfstrt <= wr_data[3][7:0];
            if (ddfstop_wr) ddfstop <= wr_data[3][7:0];
            if (reg_commit) begin
                if (rga == R_DMACON) dmacon <= cdb[15] ? dmacon | cdb[10:0] : dmacon & ~cdb[10:0];
                for (int i = 0; i < 4; i++) if (ro == (R_AUD0 + 8'(8 * i))) begin
                    if (rga[1]) audlc[i][15:1] <= cdb[15:1]; else audlc[i][20:16] <= cdb[4:0];
                end
            end
        end
    end

    always_comb begin
        reg_dout = '0;
        case (rga)
            R_DMACONR: reg_dout = {1'b0, blit_busy, blit_zero, 2'b00, dmacon};
            R_VPOSR:   reg_dout = vposr;
            R_VHPOSR:  reg_dout = vhposr;
            default: ;
        endcase
    end
    wire unused = &{1'b0, diw_high[7:3], fmode[13:4], bplcon0[11:7], bplcon0[5:3], bplcon0[0]};
endmodule
