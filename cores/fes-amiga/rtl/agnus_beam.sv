// SPDX-License-Identifier: GPL-3.0-or-later
// Beam counters and sync of Agnus: OCS (8371 PAL, 8370 NTSC) and ECS (8372A,
// 8375).
//
// hpos counts chip-bus slots using the slot numbers of the published DMA
// charts: refresh owns slots 1, 3, 5 and E2, and DDFSTRT = 38 starts a fetch
// in slot 38. The counter itself runs ahead of the chart: a 68000 that reads
// VHPOSR in slot s gets s + 5, and the line number changes when that is 2.
//
// PAL: every line has 227 slots, 312 or 313 lines.
// NTSC: lines alternate between 227 and 228 slots, 262 or 263 lines.
//
// ERSY hands the sync over to an external source, which this machine does not
// have: the beam stops when the counter reads 0 and goes on once ERSY is off.
//
// ECS adds BEAMCON0, which switches between PAL and NTSC and replaces the fixed
// line and frame lengths, blanking and syncs, each by itself, with registers.
// Their horizontal positions are slots of the chart, as hpos counts them.
module agnus_beam
    import amiga_pkg::*;
(
    input  logic        clk, rst,
    input  logic        cck_end,      // phase 7
    input  logic        ntsc,         // the chip's NTSC pin; ECS only reads it at reset
    input  chipset_t    chipset,      // constant
    input  rga_t        rga,          // register committed at cck_end
    input  logic        reg_we,
    input  logic [15:0] cdb,
    input  logic        lace, ersy,
    output logic [7:0]  hpos, last_slot,
    output logic [10:0] vpos,
    output logic        lof, lol,
    output logic        slip,         // an odd line: the Copper's slots move at its end
    output logic        harddis,      // no fixed limits for the bitplanes
    output logic        line_end, last_line,
    output logic [15:0] vposr, vhposr,
    output logic        vblank,       // no display DMA on these lines
    output logic        vblank_last,  // sprite control words load on this line
    output logic        vsync_n, hsync_n, csync_n, hblank
);
    wire ecs = chipset >= ECS;

    // BEAMCON0 and the programmable positions. ---------------------------------
    localparam int B_HARDDIS = 14, B_VARVBEN = 12, B_LOLDIS = 11, B_VARVSYEN = 9, B_VARHSYEN = 8,
                   B_VARBEAMEN = 7, B_PAL = 5, B_VARCSYEN = 4, B_CSYTRUE = 2, B_VSYTRUE = 1, B_HSYTRUE = 0;
    logic [15:0] con;
    logic [7:0]  htotal, hsstrt, hsstop, hbstrt, hbstop, hcenter;
    logic [10:0] vtotal, vsstrt, vsstop, vbstrt, vbstop;
    always_ff @(posedge clk)
        if (rst || !ecs) begin
            con <= 16'(!ntsc) << B_PAL;
            {htotal, hsstrt, hsstop, hbstrt, hbstop, hcenter} <= '0;
            {vtotal, vsstrt, vsstop, vbstrt, vbstop} <= '0;
        end else if (cck_end && reg_we)
            case (rga)
                R_BEAMCON0: con <= cdb;
                R_HTOTAL:   htotal <= cdb[7:0];
                R_HSSTRT:   hsstrt <= cdb[7:0];
                R_HSSTOP:   hsstop <= cdb[7:0];
                R_HBSTRT:   hbstrt <= cdb[7:0];
                R_HBSTOP:   hbstop <= cdb[7:0];
                R_HCENTER:  hcenter <= cdb[7:0];
                R_VTOTAL:   vtotal <= cdb[10:0];
                R_VSSTRT:   vsstrt <= cdb[10:0];
                R_VSSTOP:   vsstop <= cdb[10:0];
                R_VBSTRT:   vbstrt <= cdb[10:0];
                R_VBSTOP:   vbstop <= cdb[10:0];
                default: ;
            endcase
    wire pal     = ecs ? con[B_PAL] : !ntsc;
    wire varbeam = con[B_VARBEAMEN];
    assign harddis = con[B_HARDDIS];

    // Counters. ----------------------------------------------------------------
    wire toggle = !pal && !con[B_LOLDIS];           // long and short lines take turns
    assign slip = !lol;
    assign last_slot = varbeam ? htotal : lol ? 8'd227 : 8'd226;
    wire [10:0] frame_end = pal ? 11'd311 : 11'd261;
    assign last_line = vpos == (varbeam ? vtotal + 11'(lace && lof) : frame_end + 11'(lof));
    assign line_end  = hpos == last_slot;

    wire [10:0] line_next = last_line ? 11'd0 : ecs ? vpos + 11'd1 : {2'b00, vpos[8:0] + 9'd1};
    always_ff @(posedge clk) begin
        if (rst) begin
            hpos <= '0; vpos <= '0; lof <= 1'b1; lol <= 1'b0;
        end else if (cck_end) begin
            hpos <= line_end ? 8'd0 : hpos + 8'(!(ersy && vhposr[7:0] == 8'd0));
            if (line_end) begin
                lol  <= toggle & ~lol;
                vpos <= line_next;
                if (last_line && lace) lof <= ~lof;
            end
            if (reg_we && rga == R_VPOSW) begin
                lof <= cdb[15];
                vpos[8] <= cdb[0];
                // Bit 7 is LOL, but whatever is written, the line becomes a short one (photos: vAmigaTS
                // ntsc1, ntsc2 and ntsc5).
                if (ecs) begin lol <= 1'b0; vpos[10:9] <= cdb[2:1]; end
            end
            if (reg_we && rga == R_VHPOSW) begin
                vpos[7:0] <= cdb[15:8];
                hpos <= cdb[7:0] >= 8'd4 ? cdb[7:0] - 8'd4 : 8'd0;
            end
        end
    end

    // Counter as software sees it.
    logic [8:0]  h_ahead;
    logic [10:0] v_ahead;
    always_comb begin
        h_ahead = {1'b0, hpos} + 9'd5;
        v_ahead = vpos;
        if (h_ahead > {1'b0, last_slot}) begin
            h_ahead = h_ahead - {1'b0, last_slot} - 9'd1;
            if (h_ahead >= 9'd2) v_ahead = line_next;
        end
    end
    // Agnus ID: 00 for the PAL 8371, 10 for the NTSC 8370; 20 and 30 for ECS. It
    // follows the pin, not BEAMCON0.
    assign vposr  = {lof, 1'b0, ecs, ntsc, {2'b00, {2{chipset >= AGA}}}, (ecs || ntsc) && lol, 4'd0, v_ahead[10:8]};
    assign vhposr = {v_ahead[7:0], h_ahead[7:0]};

    // Blanking. The programmable one starts with line VBSTRT and ends before VBSTOP.
    wire varvb = con[B_VARVBEN];
    logic vb_q;
    wire  vb_now = vpos == vbstop ? 1'b0 : vpos == vbstrt ? 1'b1 : vb_q;
    always_ff @(posedge clk)
        if (rst || !varvb) vb_q <= 1'b1;
        else if (cck_end)  vb_q <= vb_now;
    assign vblank      = varvb ? vb_now : vpos < (pal ? 11'd26 : 11'd21);
    assign vblank_last = varvb ? vb_now && line_next == vbstop : vpos == (pal ? 11'd25 : 11'd20);

    // Analogue sync. Horizontal sync is 17 slots (4.7 us) from slot 12 hex.
    // Vertical sync is 2.5 lines PAL and 3 lines NTSC. It starts with line 3 in
    // a long frame and half a line earlier in a short one, which puts the starts
    // of interlaced fields exactly half a frame apart.
    localparam logic [7:0] HS_ON = 8'h12, HS_OFF = 8'h23, HALF = 8'h84;
    logic vs, hs_var, vs_var;
    always_comb begin
        if (lof) vs = (vpos == 3 && hpos >= HS_ON) || vpos == 4 ||
                      (!pal ? vpos == 5 || (vpos == 6 && hpos < HS_ON) : vpos == 5 && hpos < HALF);
        else     vs = (vpos == 2 && hpos >= HALF) || vpos == 3 || vpos == 4 ||
                      (vpos == 5 && hpos < (!pal ? HALF : HS_ON));
    end
    // The programmable vertical sync changes with the start of the horizontal one.
    // In the long fields of an interlaced picture it does so at HCENTER.
    wire [7:0] vs_at = lace && lof ? hcenter : hsstrt;
    always_ff @(posedge clk)
        if (rst || !ecs) begin hs_var <= 1'b0; vs_var <= 1'b0; end
        else begin
            if (hpos == hsstop) hs_var <= 1'b0; else if (hpos == hsstrt) hs_var <= 1'b1;
            if (hpos == vs_at) begin
                if (vpos == vsstop) vs_var <= 1'b0; else if (vpos == vsstrt) vs_var <= 1'b1;
            end
        end
    wire hs_out = con[B_VARHSYEN] ? hs_var : hpos >= HS_ON && hpos < HS_OFF;
    wire vs_out = con[B_VARVSYEN] ? vs_var : vs;
    logic hb_var;
    // Serrations are not generated: csync is the exclusive form.
    always_ff @(posedge clk) begin
        if (rst || !ecs || hpos == hbstop) hb_var <= 1'b0; else if (hpos == hbstrt) hb_var <= 1'b1;
        hsync_n <= ~hs_out ^ con[B_HSYTRUE];
        vsync_n <= ~vs_out ^ con[B_VSYTRUE];
        csync_n <= ~(hs_out ^ vs_out) ^ con[B_CSYTRUE];
        hblank  <= varbeam || con[B_VARCSYEN] ? hb_var : hpos >= 8'h0F && hpos < 8'h35;
    end
    wire unused = &{1'b0, con[15], con[13], con[10], con[6], con[3]};
endmodule
