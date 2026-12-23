// SPDX-License-Identifier: GPL-3.0-or-later
// OCS Denise (8362): bitplane serialisers, sprites, priority, collisions,
// colour, and the controller-port counters.
//
// hcnt is Denise's own horizontal counter in low-resolution pixels, set by the
// line strobe so that it is twice Agnus's slot number. DIWSTRT/DIWSTOP and the
// sprite positions compare against it.
module denise
    import amiga_pkg::*;
(
    input  logic        clk, rst,
    input  logic [2:0]  phase,
    input  rga_t        rga,
    input  logic        rga_we,
    input  logic        clx_read,       // CLXDAT is being read this slot
    input  logic [15:0] cdb,
    output logic [15:0] reg_dout,
    // Controller ports, active low: {right/HQ, left/VQ, back/H, forward/V}.
    input  logic [3:0]  joy0_n, joy1_n,
    output logic [11:0] rgb             // changes at most every 14 MHz pixel
);
    wire ce7     = phase[1:0] == 2'd3;      // low-resolution pixel edge
    wire ce14    = phase[0];                // high-resolution pixel edge
    wire cck_end = phase == 3'd7;

    logic [15:0] con0;
    logic [7:0]  con1, diw_h0, diw_h1;
    logic [6:0]  con2;
    logic [15:0] clxcon;
    logic [11:0] color [32];
    wire hires = con0[15];
    wire ham   = con0[11];
    wire dpf   = con0[10];
    wire [2:0] bpu = con0[14:12];

    wire strobe = rga_we && (rga == R_STRHOR || rga == R_STRVBL || rga == R_STREQU);
    logic [8:0] hcnt;
    wire  [8:0] hnext = hcnt + 9'd1;
    always_ff @(posedge clk)
        if (rst) hcnt <= '0;
        else if (strobe) hcnt <= 9'd4;       // the strobe is in slot 1
        else if (ce7) hcnt <= hnext;

    // Bitplanes. BPL1DAT moves all six words to the holding latches; each
    // playfield loads its serialisers when the counter reaches its scroll.
    logic [15:0] dat [6], hold [6], sh [6];
    logic [1:0]  pending;
    wire [1:0] load;
    assign load[0] = pending[0] && ce7 && (hires ? hcnt[2:0] == con1[2:0] : hcnt[3:0] == con1[3:0]);
    assign load[1] = pending[1] && ce7 && (hires ? hcnt[2:0] == con1[6:4] : hcnt[3:0] == con1[7:4]);
    wire bpl1_write = rga_we && rga == R_BPL1DAT;
    always_ff @(posedge clk) begin
        if (rst) begin
            pending <= '0;
            for (int i = 0; i < 6; i++) begin dat[i] <= '0; hold[i] <= '0; sh[i] <= '0; end
        end else begin
            for (int i = 0; i < 6; i++) begin
                // BPLCON0 decides which serialisers load; what is in them runs out.
                if (load[i & 1] && (bpu == 3'd7 || 3'(i) < bpu)) sh[i] <= hold[i];
                else if (hires ? ce14 : ce7) sh[i] <= {sh[i][14:0], 1'b0};
                if (rga_we && rga == R_BPL1DAT + 8'(i)) dat[i] <= cdb;
                if (bpl1_write) hold[i] <= i == 0 ? cdb : dat[i];
            end
            pending <= bpl1_write ? 2'b11 : pending & ~load;
        end
    end
    logic [5:0] bp;
    always_comb
        for (int i = 0; i < 6; i++) bp[i] = sh[i][15];

    // Display window. The border also covers a line until its first BPL1DAT.
    logic win, line_live;
    always_ff @(posedge clk)
        if (rst) begin win <= 1'b0; line_live <= 1'b0; end
        else begin
            if (ce7) begin
                if (hnext == {1'b0, diw_h0}) win <= 1'b1;
                if (hnext == {1'b1, diw_h1}) win <= 1'b0;
            end
            if (strobe) line_live <= 1'b0;
            else if (bpl1_write) line_live <= 1'b1;
        end
    wire show = win && line_live;

    // Sprites. Writing DATA arms a sprite, writing CTL disarms it.
    logic [8:0]  sph [8];
    logic [15:0] spa [8], spb [8], ssa [8], ssb [8];
    logic [7:0]  armed, attach;
    always_ff @(posedge clk) begin
        if (rst) begin
            armed <= '0; attach <= '0;
            for (int i = 0; i < 8; i++) begin
                sph[i] <= '0; spa[i] <= '0; spb[i] <= '0; ssa[i] <= '0; ssb[i] <= '0;
            end
        end else
            for (int i = 0; i < 8; i++) begin
                if (ce7) begin
                    if (armed[i] && hcnt == sph[i]) begin ssa[i] <= spa[i]; ssb[i] <= spb[i]; end
                    else begin ssa[i] <= {ssa[i][14:0], 1'b0}; ssb[i] <= {ssb[i][14:0], 1'b0}; end
                end
                if (rga_we && rga[8:3] == 6'(R_SPR0POS >> 2) + 6'(i))
                    case (rga[2:1])
                        2'd0: sph[i][8:1] <= cdb[7:0];
                        2'd1: begin sph[i][0] <= cdb[0]; attach[i] <= cdb[7]; armed[i] <= 1'b0; end
                        2'd2: begin spa[i] <= cdb; armed[i] <= 1'b1; end
                        2'd3: spb[i] <= cdb;
                    endcase
            end
    end

    // Priority. -------------------------------------------------------------
    logic [1:0] sp [8];
    logic [3:0] grp_on;
    logic [4:0] spr_color;
    logic [2:0] spr_group;              // 4: no sprite pixel
    always_comb begin
        spr_color = 5'd16; spr_group = 3'd4;
        for (int i = 0; i < 8; i++) sp[i] = {ssb[i][15], ssa[i][15]};
        for (int g = 3; g >= 0; g--) begin
            grp_on[g] = |{sp[2*g+1], sp[2*g]};
            if (grp_on[g]) begin
                spr_group = 3'(g);
                if (attach[2*g+1])        spr_color = {1'b1, sp[2*g+1], sp[2*g]};
                else if (sp[2*g] != 0)    spr_color = {1'b1, 2'(g), sp[2*g]};
                else                      spr_color = {1'b1, 2'(g), sp[2*g+1]};
            end
        end
    end
    wire [2:0] pf1 = {bp[4], bp[2], bp[0]};
    wire [2:0] pf2 = {bp[5], bp[3], bp[1]};
    logic [5:0] pf_index;
    logic       pf_solid, sprite_wins;
    logic [2:0] pf_prio;
    always_comb begin
        if (dpf) begin
            pf_solid = pf1 != 0 || pf2 != 0;
            if (pf2 != 0 && (con2[6] || pf1 == 0)) begin
                pf_index = {3'b001, pf2}; pf_prio = con2[5:3];
            end else begin
                pf_index = {3'b000, pf1}; pf_prio = con2[2:0];
            end
        end else begin
            pf_index = bp; pf_solid = bp != 0; pf_prio = con2[5:3];
        end
        sprite_wins = spr_group != 3'd4 && (!pf_solid || spr_group < pf_prio);
    end

    // Collisions. Odd planes form playfield 1, even planes playfield 2.
    logic [14:0] clxdat, hit;
    logic        odd_m, even_m;
    logic [3:0]  sg;
    always_comb begin
        odd_m  = !(|({clxcon[10], clxcon[8], clxcon[6]} & ({bp[4], bp[2], bp[0]} ^ {clxcon[4], clxcon[2], clxcon[0]})));
        even_m = !(|({clxcon[11], clxcon[9], clxcon[7]} & ({bp[5], bp[3], bp[1]} ^ {clxcon[5], clxcon[3], clxcon[1]})));
        for (int g = 0; g < 4; g++) sg[g] = sp[2*g] != 0 || (clxcon[12+g] && sp[2*g+1] != 0);
        hit = {sg[2] & sg[3], sg[1] & sg[3], sg[1] & sg[2], sg[0] & sg[3], sg[0] & sg[2], sg[0] & sg[1],
               {4{even_m}} & sg, {4{odd_m}} & sg, odd_m & even_m};
    end
    always_ff @(posedge clk)
        if (rst) clxdat <= '0;
        else if (clx_read && cck_end) clxdat <= '0;
        else if (ce14 && show) clxdat <= clxdat | hit;

    // Colour. ---------------------------------------------------------------
    typedef enum logic [2:0] {C_REG, C_HALF, C_BLUE, C_RED, C_GREEN} mode_t;
    typedef struct packed {
        logic       show, sprite;
        mode_t      mode;
        logic [4:0] index;
        logic [3:0] data;
    } pixel_t;
    // A colour register write shows three high-resolution pixels earlier than
    // a serialiser output of the same slot, so the pixels are delayed here.
    localparam int PIXEL_DELAY = 3;
    pixel_t px_now, px [PIXEL_DELAY + 1];
    always_comb begin
        px_now = '{show: show, sprite: show && sprite_wins, mode: C_REG, index: 5'd0, data: bp[3:0]};
        if (show && sprite_wins) px_now.index = spr_color;
        else if (show) begin
            px_now.index = pf_index[4:0];
            if (bpu >= 3'd5 && !hires && !dpf) begin
                if (ham) begin
                    px_now.index = {1'b0, bp[3:0]};
                    case (bp[5:4])
                        2'b01: px_now.mode = C_BLUE;
                        2'b10: px_now.mode = C_RED;
                        2'b11: px_now.mode = C_GREEN;
                        default: ;
                    endcase
                end else if (bp[5]) px_now.mode = C_HALF;
            end
        end
    end
    logic p_step;
    always_ff @(posedge clk) begin
        p_step <= ce14 && !rst;
        if (rst) for (int i = 0; i <= PIXEL_DELAY; i++) px[i] <= '0;
        else if (ce14) begin
            px[0] <= px_now;
            for (int i = 1; i <= PIXEL_DELAY; i++) px[i] <= px[i-1];
        end
    end
    pixel_t p;
    assign p = px[PIXEL_DELAY];
    logic [11:0] ham_hold, base, ham_next;
    assign base = color[p.index];
    always_comb begin
        ham_next = base;
        case (p.mode)
            C_BLUE:  ham_next = {ham_hold[11:4], p.data};
            C_RED:   ham_next = {p.data, ham_hold[7:0]};
            C_GREEN: ham_next = {ham_hold[11:8], p.data, ham_hold[3:0]};
            default: ;
        endcase
    end
    always_ff @(posedge clk)
        if (rst) begin rgb <= '0; ham_hold <= '0; end
        else if (p_step) begin
            rgb <= p.mode == C_HALF ? {1'b0, base[11:9], 1'b0, base[7:5], 1'b0, base[3:1]} : ham_next;
            if (!p.show) ham_hold <= color[0];
            else if (!p.sprite) ham_hold <= ham_next;
        end

    // Controller counters. Two low bits come from the pins, six are counted.
    logic [15:0] joy [2];
    always_ff @(posedge clk)
        if (rst) begin joy[0] <= '0; joy[1] <= '0; end
        else begin
            for (int p = 0; p < 2; p++) begin
                automatic logic [3:0] j = p == 0 ? ~joy0_n : ~joy1_n;
                automatic logic [1:0] x = {j[3], j[3] ^ j[1]};
                automatic logic [1:0] y = {j[2], j[2] ^ j[0]};
                joy[p][1:0] <= x; joy[p][9:8] <= y;
                if (joy[p][1:0] == 2'd3 && x == 2'd0) joy[p][7:2] <= joy[p][7:2] + 6'd1;
                if (joy[p][1:0] == 2'd0 && x == 2'd3) joy[p][7:2] <= joy[p][7:2] - 6'd1;
                if (joy[p][9:8] == 2'd3 && y == 2'd0) joy[p][15:10] <= joy[p][15:10] + 6'd1;
                if (joy[p][9:8] == 2'd0 && y == 2'd3) joy[p][15:10] <= joy[p][15:10] - 6'd1;
                if (rga_we && rga == R_JOYTEST) begin
                    joy[p][7:2] <= cdb[7:2]; joy[p][15:10] <= cdb[15:10];
                end
            end
        end

    always_ff @(posedge clk)
        if (rst) begin
            con0 <= '0; con1 <= '0; con2 <= '0; clxcon <= '0; diw_h0 <= '0; diw_h1 <= '0;
            for (int i = 0; i < 32; i++) color[i] <= '0;
        end else if (rga_we) begin
            case (rga)
                R_BPLCON0: con0 <= cdb;
                R_BPLCON1: con1 <= cdb[7:0];
                R_BPLCON2: con2 <= cdb[6:0];
                R_CLXCON:  clxcon <= cdb;
                R_DIWSTRT: diw_h0 <= cdb[7:0];
                R_DIWSTOP: diw_h1 <= cdb[7:0];
                default: ;
            endcase
            if (rga[8:6] == 3'b110) color[rga[5:1]] <= cdb[11:0];
        end

    always_comb
        case (rga)
            R_CLXDAT:  reg_dout = {1'b1, clxdat};
            R_JOY0DAT: reg_dout = joy[0];
            R_JOY1DAT: reg_dout = joy[1];
            default:   reg_dout = '0;
        endcase
    wire unused = &{1'b0, con0[9:0]};
endmodule
