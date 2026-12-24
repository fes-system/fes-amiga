// SPDX-License-Identifier: GPL-3.0-or-later
// Beam counters and sync of the OCS Agnus (8371 PAL, 8370 NTSC).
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
module agnus_beam
    import amiga_pkg::*;
(
    input  logic        clk, rst,
    input  logic        cck_end,      // phase 7
    input  logic        ntsc,
    input  rga_t        rga,          // register committed at cck_end
    input  logic        reg_we,
    input  logic [15:0] cdb,
    input  logic        lace, ersy,
    output logic [7:0]  hpos, last_slot,
    output logic [8:0]  vpos,
    output logic        lof, lol,
    output logic        line_end, frame_end,
    output logic [15:0] vposr, vhposr,
    output logic        vblank,       // no display DMA on these lines
    output logic        vblank_last,  // sprite control words load on this line
    output logic        vsync_n, hsync_n, csync_n, hblank
);
    assign last_slot = (ntsc && lol) ? 8'd227 : 8'd226;
    wire [8:0] last_line = ntsc ? (lof ? 9'd262 : 9'd261) : (lof ? 9'd312 : 9'd311);
    assign line_end  = hpos == last_slot;
    assign frame_end = line_end && vpos == last_line;

    always_ff @(posedge clk) begin
        if (rst) begin
            hpos <= '0; vpos <= '0; lof <= 1'b1; lol <= 1'b0;
        end else if (cck_end) begin
            hpos <= line_end ? 8'd0 : hpos + 8'(!(ersy && vhposr[7:0] == 8'd0));
            if (line_end) begin
                lol  <= ntsc & ~lol;
                vpos <= (vpos == last_line) ? 9'd0 : vpos + 9'd1;
                if (vpos == last_line && lace) lof <= ~lof;
            end
            if (reg_we && rga == R_VPOSW) begin
                lof <= cdb[15];
                vpos[8] <= cdb[0];
            end
            if (reg_we && rga == R_VHPOSW) begin
                vpos[7:0] <= cdb[15:8];
                hpos <= cdb[7:0] >= 8'd4 ? cdb[7:0] - 8'd4 : 8'd0;
            end
        end
    end

    // Counter as software sees it.
    logic [8:0] h_ahead, v_ahead;
    always_comb begin
        h_ahead = {1'b0, hpos} + 9'd5;
        v_ahead = vpos;
        if (h_ahead > {1'b0, last_slot}) begin
            h_ahead = h_ahead - {1'b0, last_slot} - 9'd1;
            if (h_ahead >= 9'd2) v_ahead = (vpos == last_line) ? 9'd0 : vpos + 9'd1;
        end
    end
    // Agnus ID: 00 for the PAL 8371, 10 for the NTSC 8370.
    assign vposr  = {lof, 2'b00, ntsc, 4'b0000, ntsc & lol, 6'd0, v_ahead[8]};
    assign vhposr = {v_ahead[7:0], h_ahead[7:0]};

    assign vblank      = vpos < (ntsc ? 9'd21 : 9'd26);
    assign vblank_last = vpos == (ntsc ? 9'd20 : 9'd25);

    // Analogue sync. Horizontal sync is 17 slots (4.7 us) from slot 12 hex;
    // vertical sync is 2.5 lines PAL and 3 lines NTSC, moved by half a line in
    // the short field so interlaced fields interleave.
    localparam logic [7:0] HS_ON = 8'h12, HS_OFF = 8'h23, HALF = 8'h84;
    wire hs = hpos >= HS_ON && hpos < HS_OFF;
    logic vs;
    always_comb begin
        if (ntsc)
            vs = lof ? ((vpos == 3 && hpos >= HS_ON) || vpos == 4 || vpos == 5 || (vpos == 6 && hpos < HS_ON))
                     : ((vpos == 3 && hpos >= HALF) || vpos == 4 || vpos == 5 || (vpos == 6 && hpos < HALF));
        else
            vs = lof ? ((vpos == 2 && hpos >= HALF) || vpos == 3 || vpos == 4 || (vpos == 5 && hpos < HS_ON))
                     : ((vpos == 3 && hpos >= HS_ON) || vpos == 4 || (vpos == 5 && hpos < HALF));
    end
    // Serrations are not generated: csync is the exclusive form.
    always_ff @(posedge clk) begin
        hsync_n <= ~hs;
        vsync_n <= ~vs;
        csync_n <= ~(hs ^ vs);
        hblank  <= hpos >= 8'h0F && hpos < 8'h35;
    end
endmodule
