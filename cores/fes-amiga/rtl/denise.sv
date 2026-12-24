// SPDX-License-Identifier: GPL-3.0-or-later
// Denise, OCS (8362) and ECS (8373): bitplane serialisers, sprites, priority, collisions,
// colour, and the controller-port counters.
//
// hcnt is Denise's own horizontal counter in low-resolution pixels. The line
// strobe sets it to 2, so in a line of 227 slots it runs from 2 to $1C7.
// DIWSTRT, DIWSTOP and the sprite positions compare against it.
module denise
    import amiga_pkg::*;
(
    input  logic        clk, rst,
    input  chipset_t    chipset,        // constant
    input  logic [2:0]  phase,
    input  rga_t        rga,
    input  logic        rga_we,
    input  logic        clx_read,       // CLXDAT is being read this slot
    input  logic [15:0] cdb,
    output logic [15:0] reg_dout,
    // Controller ports, active low: {right/HQ, left/VQ, back/H, forward/V}.
    input  logic [3:0]  joy0_n, joy1_n,
    output logic [11:0] rgb             // a 14 MHz pixel lasts two clocks, a super high resolution one lasts one
);
    wire ce7     = phase[1:0] == 2'd3;      // low-resolution pixel edge
    wire ce14    = phase[0];                // high-resolution pixel edge
    wire cck_end = phase == 3'd7;

    logic [15:0] con0;
    logic [7:0]  con1, diw_h0, diw_h1;
    logic [9:0]  con2;
    logic [15:0] con3, diw_high;
    logic        diw_high_on;           // DIWHIGH counts until DIWSTRT or DIWSTOP is written
    logic [15:0] clxcon;
    logic [11:0] color [32];
    wire ecs   = chipset >= ECS;
    wire shres = con0[6] && ecs;            // wins over the high resolution bit
    wire hires = con0[15] && !shres;
    // BPLCON3 only works with ECSENA.
    wire border_black = con3[5] && con0[0] && ecs;
    wire ham   = con0[11];
    wire dpf   = con0[10];
    wire [2:0] bpu = con0[14:12];

    // A register write acts one slot after it was on the bus. The line strobe
    // does not wait, and neither does the high-resolution bit at the output.
    rga_t        wa;
    logic [15:0] wd;
    logic        we_q;
    always_ff @(posedge clk)
        if (rst) begin we_q <= 1'b0; wa <= '0; wd <= '0; end
        else if (cck_end) begin we_q <= rga_we; wa <= rga; wd <= cdb; end
    wire we = we_q && cck_end;

    // In the lines with equalising pulses the counter runs free, so for once it
    // meets the window edges that other lines never reach. That is an inference:
    // the photos (vAmigaTS diw10) only show that DIWSTRT $01 with DIWSTOP $FF
    // gives an open window after the vertical blank.
    wire strobe = rga_we && (rga == R_STRHOR || rga == R_STRVBL || rga == R_STREQU);
    logic [8:0] hcnt;
    wire  [8:0] hnext = strobe && rga != R_STREQU ? 9'd2 : hcnt + 9'd1;
    always_ff @(posedge clk)
        if (rst) hcnt <= '0;
        else if (ce7) hcnt <= hnext;

    // Bitplanes. BPL1DAT moves all six words to the holding latches; each
    // playfield loads its serialisers when the counter reaches its scroll.
    //
    // In high resolution a serialiser moves two bits per low-resolution pixel,
    // and the second bit fills the second half. After BPLCON0 switches high
    // resolution on, the serialiser moves by one bit for one pixel more, and
    // the second half stays empty for two. Switched off, both stop at once
    // (photos: vAmigaTS hilo, resmod1).
    logic [15:0] dat [6], hold [6], sh [6];
    logic [1:0]  pending;
    logic        hires_q, hires_qq, shres_q;
    wire         by_two = hires && hires_q;
    wire         by_four = shres && shres_q;
    wire         halves = by_two && hires_qq;
    always_ff @(posedge clk)
        if (rst) {hires_q, hires_qq, shres_q} <= '0;
        else if (ce7) {hires_q, hires_qq, shres_q} <= {hires, hires_q, shres};
    logic [1:0] load;
    always_comb
        for (int i = 0; i < 2; i++)
            load[i] = pending[i] && ce7 && (shres ? hcnt[1:0] == con1[4*i +: 2] : hires ? hcnt[2:0] == con1[4*i +: 3] :
                                            hcnt[3:0] == con1[4*i +: 4]);
    wire bpl1_write = we && wa == R_BPL1DAT;
    always_ff @(posedge clk) begin
        if (rst) begin
            pending <= '0;
            for (int i = 0; i < 6; i++) begin dat[i] <= '0; hold[i] <= '0; sh[i] <= '0; end
        end else begin
            for (int i = 0; i < 6; i++) begin
                // BPLCON0 decides which serialisers load; what is in them runs out.
                if (load[i & 1] && (bpu == 3'd7 || 3'(i) < bpu)) sh[i] <= hold[i];
                else if (ce7) sh[i] <= by_four ? {sh[i][11:0], 4'b0000} : by_two ? {sh[i][13:0], 2'b00} : {sh[i][14:0], 1'b0};
                if (we && wa == R_BPL1DAT + 8'(i)) dat[i] <= wd;
                if (bpl1_write) hold[i] <= i == 0 ? wd : dat[i];
            end
            pending <= bpl1_write ? 2'b11 : pending & ~load;
        end
    end
    wire        second = phase[1];          // second half of a low-resolution pixel
    logic [5:0] bp;
    always_comb
        for (int i = 0; i < 6; i++) bp[i] = second ? (by_four ? sh[i][13] : sh[i][14] && halves) : sh[i][15];
    // Super high resolution: four pixels in the time of one low-resolution pixel.
    logic [1:0] quarter [4];
    always_comb for (int i = 0; i < 4; i++) quarter[i] = {sh[1][15-i], sh[0][15-i]};

    // Display window. The border also covers a line until its first BPL1DAT. With
    // BRDRBLNK the edge can be seen: on an A500+ it is two high-resolution pixels to
    // the left of what a Copper write of the same slot does (photo: vAmigaTS brdcop).
    // The comparison is made after the counter and the registers have moved.
    logic win, line_live, moved;
    always_ff @(posedge clk)
        if (rst) begin win <= 1'b0; line_live <= 1'b0; moved <= 1'b0; end
        else begin
            moved <= ce7;
            if (moved && hcnt == {diw_high_on && diw_high[5], diw_h0}) win <= 1'b1;
            if (moved && hcnt == {!diw_high_on || diw_high[13], diw_h1}) win <= 1'b0;
            if (strobe) line_live <= 1'b0;
            else if (we_q && wa == R_BPL1DAT && phase == (ecs ? 3'd3 : 3'd7)) line_live <= 1'b1;
        end
    wire show = win && line_live;

    // Sprites. Writing DATA arms a sprite, writing CTL disarms it. A write that
    // lands together with the start of the sprite is too late for the position
    // and for arming, but the new data is shown.
    //
    // In super high resolution a sprite pixel is as wide as one of high resolution,
    // and SHSH1 in CTL moves the sprite by one of those.
    logic [8:0]  sph [8];
    logic [15:0] spa [8], spb [8];
    logic [16:0] ssa [8], ssb [8];      // one bit more, for a start half a pixel late
    logic [7:0]  armed, attach, late, spr_start;
    always_ff @(posedge clk) begin
        if (rst) begin
            armed <= '0; attach <= '0; late <= '0; spr_start <= '0;
            for (int i = 0; i < 8; i++) begin
                sph[i] <= '0; spa[i] <= '0; spb[i] <= '0; ssa[i] <= '0; ssb[i] <= '0;
            end
        end else
            for (int i = 0; i < 8; i++) begin
                if (ce7) spr_start[i] <= armed[i] && hcnt == sph[i];
                if (moved) begin
                    ssa[i] <= spr_start[i] ? {spa[i], 1'b0} >> (late[i] && shres) : ssa[i] << (shres ? 2 : 1);
                    ssb[i] <= spr_start[i] ? {spb[i], 1'b0} >> (late[i] && shres) : ssb[i] << (shres ? 2 : 1);
                end
                if (we && wa[8:3] == 6'(R_SPR0POS >> 2) + 6'(i))
                    case (wa[2:1])
                        2'd0: sph[i][8:1] <= wd[7:0];
                        2'd1: begin sph[i][0] <= wd[0]; attach[i] <= wd[7]; late[i] <= wd[4]; armed[i] <= 1'b0; end
                        2'd2: begin spa[i] <= wd; armed[i] <= 1'b1; end
                        2'd3: spb[i] <= wd;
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
        for (int i = 0; i < 8; i++) sp[i] = second && shres ? {ssb[i][15], ssa[i][15]} : {ssb[i][16], ssa[i][16]};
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
    // Super high resolution: the sprite pixels of both halves of a low-resolution pixel.
    // Sprites 4 to 7 do not show (photos of an A500+: vAmigaTS spralign, diwclip1).
    // They could also be behind the playfield there; the photos leave that open.
    logic [1:0] spr_half [2];
    logic       spr_first [2];          // the pixel is from sprites 0 and 1
    always_comb
        for (int h = 0; h < 2; h++) begin
            spr_half[h] = '0;
            for (int i = 3; i >= 0; i--)
                if ({ssb[i][16-h], ssa[i][16-h]} != 0) spr_half[h] = {ssb[i][16-h], ssa[i][16-h]};
            spr_first[h] = {ssb[0][16-h], ssa[0][16-h], ssb[1][16-h], ssa[1][16-h]} != 0;
        end
    // Dual playfield. BPLCON0's bit reaches the colour index one low-resolution
    // pixel before it reaches the choice of the playfield. So switching it on
    // gives one pixel of colour 0, because neither playfield is chosen yet, and
    // switching it off leaves bit 3 set for one pixel where playfield 2 was in
    // front (seen on photos of an A500 with OCS chips).
    logic dpf_mix;
    always_ff @(posedge clk)
        if (rst) dpf_mix <= 1'b0;
        else if (we_q && wa == R_BPLCON0 && phase == 3'd3) dpf_mix <= wd[10];
    wire [2:0] pf1 = {bp[4], bp[2], bp[0]};
    wire [2:0] pf2 = {bp[5], bp[3], bp[1]};
    wire       pf2_front = pf2 != 0 && (con2[6] || pf1 == 0);
    wire [2:0] pf_prio = dpf && !pf2_front ? con2[2:0] : con2[5:3];
    wire       prio_ok = pf_prio <= 3'd4;               // 5 to 7 choose nothing
    wire       sel1 = dpf && !pf2_front && prio_ok;
    wire       sel2 = dpf && pf2_front && prio_ok;
    logic [4:0] pf_index;
    logic       sprite_wins;
    always_comb begin
        if (dpf_mix) pf_index = {2'b00, ({3{sel1}} & pf1) | ({3{sel2}} & pf2)};
        else begin
            pf_index = bp[4:0];
            // With a single playfield a set bit in plane 5 then hides planes 1 to 4.
            if (!prio_ok && !dpf && bp[4] && !ham) pf_index[3:0] = '0;
        end
        if (sel2) pf_index[3] = 1'b1;
        sprite_wins = spr_group != 3'd4 && (bp == 0 || spr_group < pf_prio);
    end

    // Collisions. Odd planes form playfield 1, even planes playfield 2. With a
    // single playfield, playfield 1 only matches where playfield 2 does too.
    // The display window gets here one pixel late: where the bitplane data just
    // fills the window an A500 still reports the empty planes next to it. That
    // it is the pixel on the right and not the one on the left is a guess.
    logic [14:0] clxdat, hit;
    logic        odd_m, even_m, show_q;
    logic [3:0]  sg;
    always_comb begin
        even_m = !(|({clxcon[11], clxcon[9], clxcon[7]} & ({bp[5], bp[3], bp[1]} ^ {clxcon[5], clxcon[3], clxcon[1]})));
        odd_m  = !(|({clxcon[10], clxcon[8], clxcon[6]} & ({bp[4], bp[2], bp[0]} ^ {clxcon[4], clxcon[2], clxcon[0]}))) &&
                 (dpf || even_m);
        for (int g = 0; g < 4; g++) sg[g] = sp[2*g] != 0 || (clxcon[12+g] && sp[2*g+1] != 0);
        hit = {sg[2] & sg[3], sg[1] & sg[3], sg[1] & sg[2], sg[0] & sg[3], sg[0] & sg[2], sg[0] & sg[1],
               {4{even_m}} & sg, {4{odd_m}} & sg, odd_m & even_m};
    end
    always_ff @(posedge clk)
        if (rst) begin clxdat <= '0; show_q <= 1'b0; end
        else begin
            if (ce7) show_q <= show;
            if (clx_read && cck_end) clxdat <= '0;
            else if (ce14 && show_q && (!second || halves)) clxdat <= clxdat | hit;
        end

    // Colour. ---------------------------------------------------------------
    typedef enum logic [2:0] {C_REG, C_HALF, C_BLUE, C_RED, C_GREEN} mode_t;
    typedef struct packed {
        logic       show, sprite, sprite_b, split, low;
        mode_t      mode;
        logic [4:0] index, index_b, sprite_index;
        logic [3:0] data;
    } pixel_t;
    // A colour register write shows three high-resolution pixels earlier than
    // a serialiser output of the same slot, so the pixels are delayed here.
    localparam int PIXEL_DELAY = 3;
    pixel_t px_now, px [PIXEL_DELAY + 1];
    always_comb begin
        px_now = '{show: show, sprite: show && sprite_wins, sprite_b: 1'b0, split: shres, low: second, mode: C_REG,
                   index: 5'd0, index_b: 5'd0, sprite_index: spr_color,
                   data: 4'd0};
        if (show) begin
            px_now.index = pf_index;
            px_now.data  = pf_index[3:0];
            if (ham) begin
                px_now.index[4] = 1'b0;
                case (bp[5:4])
                    2'b01: px_now.mode = C_BLUE;
                    2'b10: px_now.mode = C_RED;
                    2'b11: px_now.mode = C_GREEN;
                    default: ;
                endcase
            // Half brightness works in high resolution too, for what little a program can put
            // into plane 6 there (photos: vAmigaTS copbpl1h, copbpl2h).
            end else if (bp[5] && !dpf_mix && !(con2[9] && ecs)) px_now.mode = C_HALF;
            // Super high resolution has no time for a look-up per pixel. The first and
            // the third pixel of four share one, and so do the second and the fourth.
            // Both have a hand in the number of the colour, and each gets half of its
            // bits: two for each of red, green and blue (photos of an A500+: vAmigaTS
            // shspot1 to 16, shramp1 to 7). That the first pixel of a pair is the one
            // with the upper bits is what graphics.library's colour tables expect.
            if (shres) begin
                px_now.mode     = C_REG;
                px_now.index    = {1'b0, quarter[2], quarter[0]};
                px_now.index_b  = {1'b0, quarter[3], quarter[1]};
                // Two sprite pixels share a colour in the same way, from the upper 16
                // (Hardware Reference Manual, appendix C).
                px_now.sprite_index = {1'b1, spr_half[1], spr_half[0]};
                px_now.sprite   = spr_half[second] != 0 && (quarter[{second, 1'b0}] == 0 || (spr_first[second] ? 3'd0 : 3'd1) < pf_prio);
                px_now.sprite_b = spr_half[second] != 0 && (quarter[{second, 1'b1}] == 0 || (spr_first[second] ? 3'd0 : 3'd1) < pf_prio);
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
    // A sprite covers the playfield. Hold and modify goes on underneath, so the
    // sprite's colour does not smear into the pixels after it. No photo shows
    // this; it is taken from "applies to playfield pixels only".
    logic [11:0] ham_hold, base, ham_next;
    assign base = color[p.split && !p_step ? p.index_b : p.index];
    always_comb begin
        ham_next = base;
        case (p.mode)
            C_BLUE:  ham_next = {ham_hold[11:4], p.data};
            C_RED:   ham_next = {p.data, ham_hold[7:0]};
            C_GREEN: ham_next = {ham_hold[11:8], p.data, ham_hold[3:0]};
            default: ;
        endcase
    end
    // In low resolution the first half of a pixel stays for the second. This
    // stage sees BPLCON0 four pixels before what the serialisers make of it
    // gets here. High resolution goes off at once. It takes three pixels to come
    // on, so that the last pixel of low resolution stays whole (photos: vAmigaTS
    // resmod3).
    logic       out_hires;
    logic [2:0] out_hires_q;
    always_ff @(posedge clk)
        if (rst) begin out_hires <= 1'b0; out_hires_q <= '0; end
        else begin
            if (rga_we && rga == R_BPLCON0) out_hires <= cdb[15] || (cdb[6] && ecs);
            if (ce7) out_hires_q <= {out_hires_q[1:0], out_hires};
        end
    wire blank = border_black && !p.show;
    function automatic logic [11:0] half_of(input logic [11:0] c, input logic low);
        return low ? {{2{c[9:8]}}, {2{c[5:4]}}, {2{c[1:0]}}} : {{2{c[11:10]}}, {2{c[7:6]}}, {2{c[3:2]}}};
    endfunction
    wire hold_half = second && !(out_hires && &out_hires_q);
    always_ff @(posedge clk)
        if (rst) begin rgb <= '0; ham_hold <= '0; end
        else if (p.split) begin
            rgb <= blank ? '0 : half_of((p_step ? p.sprite : p.sprite_b) ? color[p.sprite_index] : base, p.low);
            ham_hold <= color[0];
        end else if (p_step && !hold_half) begin
            rgb <= blank ? '0 : p.sprite ? color[p.sprite_index] :
                   p.mode == C_HALF ? {1'b0, base[11:9], 1'b0, base[7:5], 1'b0, base[3:1]} : ham_next;
            ham_hold <= p.show ? ham_next : color[0];
        end

    // Controller counters. Two low bits come from the pins, six are counted.
    logic [15:0] joy [2];
    always_ff @(posedge clk)
        if (rst) begin joy[0] <= '0; joy[1] <= '0; end
        else begin
            for (int i = 0; i < 2; i++) begin
                automatic logic [3:0] j = i == 0 ? ~joy0_n : ~joy1_n;
                automatic logic [1:0] x = {j[3], j[3] ^ j[1]};
                automatic logic [1:0] y = {j[2], j[2] ^ j[0]};
                joy[i][1:0] <= x; joy[i][9:8] <= y;
                if (joy[i][1:0] == 2'd3 && x == 2'd0) joy[i][7:2] <= joy[i][7:2] + 6'd1;
                if (joy[i][1:0] == 2'd0 && x == 2'd3) joy[i][7:2] <= joy[i][7:2] - 6'd1;
                if (joy[i][9:8] == 2'd3 && y == 2'd0) joy[i][15:10] <= joy[i][15:10] + 6'd1;
                if (joy[i][9:8] == 2'd0 && y == 2'd3) joy[i][15:10] <= joy[i][15:10] - 6'd1;
                if (we && wa == R_JOYTEST) begin
                    joy[i][7:2] <= wd[7:2]; joy[i][15:10] <= wd[15:10];
                end
            end
        end

    always_ff @(posedge clk)
        if (rst) begin
            con0 <= '0; con1 <= '0; con2 <= '0; con3 <= '0; diw_high <= '0; diw_high_on <= 1'b0; clxcon <= '0; diw_h0 <= '0; diw_h1 <= '0;
            for (int i = 0; i < 32; i++) color[i] <= '0;
        end else if (we) begin
            case (wa)
                R_BPLCON0: con0 <= wd;
                R_BPLCON1: con1 <= wd[7:0];
                R_BPLCON2: con2 <= wd[9:0];
                R_BPLCON3: con3 <= wd;
                R_CLXCON:  clxcon <= wd;
                // A photo of an A500+ shows that either of these cancels both bits of DIWHIGH (vAmigaTS diwswitch1).
                R_DIWSTRT: begin diw_h0 <= wd[7:0]; diw_high_on <= 1'b0; end
                R_DIWSTOP: begin diw_h1 <= wd[7:0]; diw_high_on <= 1'b0; end
                R_DIWHIGH: if (ecs) begin diw_high <= wd; diw_high_on <= 1'b1; end
                default: ;
            endcase
            if (wa[8:6] == 3'b110) color[wa[5:1]] <= wd[11:0];
        end

    always_comb
        case (rga)
            R_CLXDAT:  reg_dout = {1'b1, clxdat};
            R_JOY0DAT: reg_dout = joy[0];
            R_JOY1DAT: reg_dout = joy[1];
            R_DENISEID: reg_dout = ecs ? 16'hFFFC : 16'h0000;
            default:   reg_dout = '0;
        endcase
    wire unused = &{1'b0, con0[9:7], con0[5:1], con2[8:7], con3[15:6], con3[4:0], diw_high[15:14], diw_high[12:6], diw_high[4:0]};
endmodule
