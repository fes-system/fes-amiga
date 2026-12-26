// SPDX-License-Identifier: GPL-3.0-or-later
// Lisa, the AGA successor of Denise: up to 8 bitplanes and 8 sprites with 16, 32 or
// 64 bits per fetch, 256 colours of 24 bits, HAM8, and positions in steps of 35 ns.
//
// Every clock is one pixel of super high resolution (35 ns); a pixel of the other
// resolutions lasts two or four. h35 counts them: hcnt, the counter in low-resolution
// pixels that Denise has too, and the two bits below it. Where a setting exists on
// Denise its timing is taken from denise.sv, up to the clock in which rgb changes.
module lisa
    import amiga_pkg::*;
(
    input  logic        clk, rst,
    input  logic [2:0]  phase,
    input  rga_t        rga,
    input  logic        rga_we,
    input  logic        rga_dma,        // a fetch for a bitplane or a sprite: its data is on fetch
    input  logic        clx_read,       // CLXDAT is being read this slot
    input  logic [15:0] cdb,
    input  logic [63:0] fetch,          // first pixel in bit 63; FMODE says how much of it counts
    output logic        color_read,     // RDRAM: the colours can be read, not written
    output logic [15:0] reg_dout,       // colours are there one clock after rga, the rest at once
    // Controller ports, active low: {right/HQ, left/VQ, back/H, forward/V}.
    input  logic [3:0]  joy0_n, joy1_n,
    output logic [23:0] rgb             // a new pixel every clock
);
    wire ce7     = phase[1:0] == 2'd3;      // low-resolution pixel edge
    wire cck_end = phase == 3'd7;

    logic [15:0] con0, con1, con2, con3, con4, fmode, clxcon, diw_high;
    logic [7:0]  diw_h0, diw_h1;
    logic        diw_high_on;           // DIWHIGH counts until DIWSTRT or DIWSTOP is written
    logic [7:0]  clxcon2;
    assign       color_read = con2[8];
    wire         shres = con0[6];           // wins over the high resolution bit
    wire         hires = con0[15] && !shres;
    wire         ham   = con0[11];
    wire         dpf   = con0[10];
    wire  [3:0]  bpu   = con0[4] ? 4'd8 : {1'b0, con0[14:12]};
    wire         ham8  = ham && bpu == 4'd8;
    wire         ehb   = bpu == 4'd6 && !ham && !dpf && !con2[9];
    // These bits of BPLCON3 only work with ECSENA. The others always do.
    wire         border_black  = con3[5] && con0[0];
    wire         border_sprite = con3[1] && con0[0] && !border_black;

    // A register write acts one slot after it was on the bus. The line strobe does not wait.
    rga_t        wa;
    logic [15:0] wd;
    logic [63:0] ww;
    logic        we_q;
    always_ff @(posedge clk)
        if (rst) begin we_q <= 1'b0; wa <= '0; wd <= '0; ww <= '0; end
        else if (cck_end) begin
            we_q <= rga_we; wa <= rga; wd <= cdb;
            ww <= rga_dma ? fetch : {4{cdb}};
        end
    wire we = we_q && cck_end;

    wire strobe = rga_we && (rga == R_STRHOR || rga == R_STRVBL || rga == R_STREQU);
    logic [8:0] hcnt;
    always_ff @(posedge clk)
        if (rst) hcnt <= '0;
        else if (ce7) hcnt <= strobe && rga != R_STREQU ? 9'd2 : hcnt + 9'd1;
    wire [10:0] h35 = {hcnt, phase[1:0]};
    wire [10:0] h35_next = h35 - 11'd3;     // position of the pixel that starts with the next clock, less a pixel

    // How much of a fetch counts.
    function automatic logic [63:0] keep(input logic [63:0] v, input logic [1:0] mode);
        case (mode)
            2'd0:       return {v[63:48], 48'd0};
            2'd1, 2'd2: return {v[63:32], 32'd0};
            default:    return v;
        endcase
    endfunction

    // Bitplanes. ------------------------------------------------------------
    // BPL1DAT moves all words to the holding latches. A playfield loads its
    // serialisers when the counter reaches its scroll, which repeats after as
    // many pixels as one fetch holds. BPLCON1 has the eight bits in three places.
    // The latches change at the end of the first low-resolution pixel after the
    // write. So the three largest fine scrolls, whose load comes before that, still
    // take the words before and show the picture a whole fetch later.
    logic [63:0] dat [8], hold [8], sh [8];
    logic [1:0]  pending, load, step;
    logic [7:0]  scroll [2];
    assign scroll[0] = {con1[11:10], con1[3:0], con1[9:8]};
    assign scroll[1] = {con1[15:14], con1[7:4], con1[13:12]};
    logic [7:0] period;                 // clocks per fetch, less one
    always_comb begin
        case (fmode[1:0])
            2'd0:       period = 8'h3F;
            2'd1, 2'd2: period = 8'h7F;
            default:    period = 8'hFF;
        endcase
        if (hires) period = period >> 1;
        if (shres) period = period >> 2;
        for (int i = 0; i < 2; i++) begin
            automatic logic [7:0] d = h35_next[7:0] - scroll[i];
            load[i] = pending[i] && (d & period) == 0;
            step[i] = shres || (hires ? !d[0] : d[1:0] == 0);
        end
    end
    logic [2:0] bpl1_write;             // one to three clocks ago
    always_ff @(posedge clk)
        if (rst) begin
            pending <= '0; bpl1_write <= '0;
            for (int i = 0; i < 8; i++) begin dat[i] <= '0; hold[i] <= '0; sh[i] <= '0; end
        end else begin
            for (int i = 0; i < 8; i++) begin
                // BPLCON0 decides which serialisers load; what is in them runs out.
                if (load[i & 1] && 4'(i) < bpu) sh[i] <= keep(hold[i], fmode[1:0]);
                else if (step[i & 1]) sh[i] <= sh[i] << 1;
                if (we && wa == R_BPL1DAT + 8'(i)) dat[i] <= ww;
                if (bpl1_write[2]) hold[i] <= dat[i];
            end
            bpl1_write <= {bpl1_write[1:0], we && wa == R_BPL1DAT};
            pending <= bpl1_write[2] ? 2'b11 : pending & ~load;
        end

    // Display window. The border also covers a line until its first BPL1DAT.
    logic win, live, live_q;
    logic [7:0] bp;
    always_ff @(posedge clk)
        if (rst) begin win <= 1'b0; live <= 1'b0; live_q <= 1'b0; bp <= '0; end
        else begin
            if (h35 == (diw_high_on ? {diw_high[5], diw_h0, diw_high[4:3]} : {1'b0, diw_h0, 2'b00})) win <= 1'b1;
            if (h35 == (diw_high_on ? {diw_high[13], diw_h1, diw_high[12:11]} : {1'b1, diw_h1, 2'b00})) win <= 1'b0;
            if (strobe) live <= 1'b0;
            else if (we_q && wa == R_BPL1DAT && phase == 3'd3) live <= 1'b1;
            live_q <= live;
            for (int i = 0; i < 8; i++) bp[i] <= sh[i][63];
        end
    wire show = win && live_q;

    // Sprites. Writing DATA arms a sprite, writing CTL disarms it. A write that
    // lands together with the start of the sprite is too late for the position
    // and for arming, but the new data is shown.
    logic [10:0] sph [8];
    logic [63:0] spa [8], spb [8], ssa [8], ssb [8];
    logic [7:0]  armed, attach, spr_start;
    logic [1:0]  spr_div [8];           // clocks left of the sprite pixel
    logic [1:0]  spr_len;
    always_comb
        case (con3[7:6])
            2'd0:    spr_len = shres ? 2'd1 : 2'd3;       // as ECS Denise
            2'd1:    spr_len = 2'd3;
            2'd2:    spr_len = 2'd1;
            default: spr_len = 2'd0;
        endcase
    always_ff @(posedge clk)
        if (rst) begin
            armed <= '0; attach <= '0; spr_start <= '0;
            for (int i = 0; i < 8; i++) begin
                sph[i] <= '0; spa[i] <= '0; spb[i] <= '0; ssa[i] <= '0; ssb[i] <= '0; spr_div[i] <= '0;
            end
        end else
            for (int i = 0; i < 8; i++) begin
                // With SSCAN2 the top bit of the position belongs to Alice.
                spr_start[i] <= armed[i] && h35_next == {sph[i][10] && !fmode[15], sph[i][9:0]};
                if (spr_start[i]) begin
                    ssa[i] <= keep(spa[i], fmode[3:2]); ssb[i] <= keep(spb[i], fmode[3:2]);
                    spr_div[i] <= spr_len;
                end else if (spr_div[i] == 0) begin
                    ssa[i] <= ssa[i] << 1; ssb[i] <= ssb[i] << 1;
                    spr_div[i] <= spr_len;
                end else spr_div[i] <= spr_div[i] - 2'd1;
                if (we && wa[8:3] == 6'(R_SPR0POS >> 2) + 6'(i))
                    case (wa[2:1])
                        2'd0: sph[i][10:3] <= wd[7:0];
                        2'd1: begin sph[i][2:0] <= {wd[0], wd[4:3]}; attach[i] <= wd[7]; armed[i] <= 1'b0; end
                        2'd2: begin spa[i] <= ww; armed[i] <= 1'b1; end
                        2'd3: spb[i] <= ww;
                    endcase
            end

    // Priority. -------------------------------------------------------------
    logic [1:0] sp [8];
    logic [3:0] spr_color;
    logic       spr_odd;                // the colour comes from the odd sprites' bank
    logic [2:0] spr_group;              // 4: no sprite pixel
    always_comb begin
        spr_color = '0; spr_odd = 1'b0; spr_group = 3'd4;
        for (int i = 0; i < 8; i++) sp[i] = {ssb[i][63], ssa[i][63]};
        for (int g = 3; g >= 0; g--)
            if ({sp[2*g+1], sp[2*g]} != 0) begin
                spr_group = 3'(g);
                spr_odd   = attach[2*g+1] || sp[2*g] == 0;
                spr_color = attach[2*g+1] ? {sp[2*g+1], sp[2*g]} : {2'(g), sp[2*g] != 0 ? sp[2*g] : sp[2*g+1]};
            end
    end
    wire [3:0] pf1 = {bp[6], bp[4], bp[2], bp[0]};
    wire [3:0] pf2 = {bp[7], bp[5], bp[3], bp[1]};
    wire       pf2_front = pf2 != 0 && (con2[6] || pf1 == 0);
    wire [2:0] pf_prio = dpf && !pf2_front ? con2[2:0] : con2[5:3];
    wire       sprite_wins = spr_group != 3'd4 && (bp == 0 || spr_group < pf_prio);

    // Collisions. Odd planes form playfield 1, even planes playfield 2. With a
    // single playfield, playfield 1 only matches where playfield 2 does too.
    // The display window gets here one low-resolution pixel late, as in Denise.
    wire  [7:0]  clx_en  = {clxcon2[7:6], clxcon[11:6]};
    wire  [7:0]  clx_bad = clx_en & (bp ^ {clxcon2[1:0], clxcon[5:0]});
    logic [14:0] clxdat, hit;
    logic [3:0]  sg, show_q;
    always_comb begin
        automatic logic even_m = (clx_bad & 8'hAA) == 0;
        automatic logic odd_m  = (clx_bad & 8'h55) == 0 && (dpf || even_m);
        for (int g = 0; g < 4; g++) sg[g] = sp[2*g] != 0 || (clxcon[12+g] && sp[2*g+1] != 0);
        hit = {sg[2] & sg[3], sg[1] & sg[3], sg[1] & sg[2], sg[0] & sg[3], sg[0] & sg[2], sg[0] & sg[1],
               {4{even_m}} & sg, {4{odd_m}} & sg, odd_m & even_m};
    end
    always_ff @(posedge clk)
        if (rst) begin clxdat <= '0; show_q <= '0; end
        else begin
            show_q <= {show_q[2:0], show};
            if (clx_read && cck_end) clxdat <= '0;
            else if (show_q[3]) clxdat <= clxdat | hit;
        end

    // Colour. ---------------------------------------------------------------
    typedef enum logic [2:0] {C_REG, C_HALF, C_BLUE, C_RED, C_GREEN} mode_t;
    typedef struct packed {
        logic       show, sprite, spr_odd;
        mode_t      mode;
        logic [7:0] index;
        logic [3:0] spr_color;
        logic [7:0] data;
        logic       keep_low;           // HAM8 leaves the two lowest bits alone
    } pixel_t;
    // Colour writes and BPLCON4 show six pixels earlier than a serialiser output of
    // the same slot. The pixels wait for that here; Denise has the same distance.
    localparam int PIXEL_DELAY = 6;
    pixel_t px_now, px [PIXEL_DELAY];
    always_comb begin
        automatic logic [2:0] of_sel = con3[12:10];
        automatic logic [7:0] pf2_offset = of_sel == 0 ? 8'd0 : 8'd1 << of_sel;
        px_now = '{show: show, sprite: (show || border_sprite) && sprite_wins, spr_odd: spr_odd, mode: C_REG, index: 8'd0,
                   spr_color: spr_color, data: 8'd0, keep_low: 1'b0};
        if (show) begin
            px_now.index = dpf ? (pf2_front ? {4'd0, pf2} + pf2_offset : {4'd0, pf1}) : bp;
            if (ham8) begin
                px_now.index    = {2'b00, bp[7:2]};
                px_now.data     = {bp[7:2], 2'b00};
                px_now.keep_low = 1'b1;
            end else if (ham) begin
                px_now.index = {4'd0, bp[3:0]};
                px_now.data  = {2{bp[3:0]}};
            end else if (ehb) begin
                px_now.index[5] = 1'b0;
                if (bp[5]) px_now.mode = C_HALF;
            end
            if (ham)
                case (ham8 ? bp[1:0] : bp[5:4])
                    2'b01: px_now.mode = C_BLUE;
                    2'b10: px_now.mode = C_RED;
                    2'b11: px_now.mode = C_GREEN;
                    default: ;
                endcase
        end
        if (border_sprite && !show && spr_group != 3'd4) px_now.sprite = 1'b1;
    end
    always_ff @(posedge clk)
        for (int i = 0; i < PIXEL_DELAY; i++) px[i] <= rst ? '0 : i == 0 ? px_now : px[i-1];

    // The table is in memory with one clock of delay: a copy for the playfields, one
    // for the sprites and one for the processor. Writes are done a clock early, so
    // that they show in the same place as in Denise. A write without LOCT sets both
    // halves of each colour, one with LOCT only the lower half.
    pixel_t p;
    logic [7:0]  pf_addr, spr_addr;
    logic [12:0] hi_pf [256], hi_spr [256], hi_cpu [256];           // the 13th bit is T, for a genlock
    logic [11:0] lo_pf [256], lo_spr [256], lo_cpu [256];
    logic [12:0] q_hi_pf, q_hi_spr, q_hi_cpu;
    logic [11:0] q_lo_pf, q_lo_spr, q_lo_cpu;
    wire early  = we_q && phase == 3'd6;
    wire pal_we = early && wa[8:6] == 3'b110 && !con2[8];
    wire [7:0] pal_addr = {con3[15:13], wa[5:1]};
    assign pf_addr  = px[PIXEL_DELAY-1].index ^ (px[PIXEL_DELAY-1].show ? con4[15:8] : 8'd0);
    assign spr_addr = {px[PIXEL_DELAY-1].spr_odd ? con4[3:0] : con4[7:4], px[PIXEL_DELAY-1].spr_color};
    always_ff @(posedge clk) begin
        if (pal_we && !con3[9]) begin
            hi_pf[pal_addr] <= {wd[15], wd[11:0]}; hi_spr[pal_addr] <= {wd[15], wd[11:0]}; hi_cpu[pal_addr] <= {wd[15], wd[11:0]};
        end
        if (pal_we) begin lo_pf[pal_addr] <= wd[11:0]; lo_spr[pal_addr] <= wd[11:0]; lo_cpu[pal_addr] <= wd[11:0]; end
        q_hi_pf  <= hi_pf[pf_addr];   q_lo_pf  <= lo_pf[pf_addr];
        q_hi_spr <= hi_spr[spr_addr]; q_lo_spr <= lo_spr[spr_addr];
        q_hi_cpu <= hi_cpu[{con3[15:13], rga[5:1]}]; q_lo_cpu <= lo_cpu[{con3[15:13], rga[5:1]}];
        p <= rst ? '0 : px[PIXEL_DELAY-1];
    end
    function automatic logic [23:0] join_halves(input logic [11:0] h, input logic [11:0] l);
        return {h[11:8], l[11:8], h[7:4], l[7:4], h[3:0], l[3:0]};
    endfunction

    // A sprite covers the playfield. Hold and modify goes on underneath.
    logic [23:0] base, ham_hold, ham_next;
    always_comb begin
        base     = join_halves(q_hi_pf[11:0], q_lo_pf);
        ham_next = base;
        case (p.mode)
            C_BLUE:  ham_next = {ham_hold[23:8], p.data[7:2], p.keep_low ? ham_hold[1:0] : p.data[1:0]};
            C_RED:   ham_next = {p.data[7:2], p.keep_low ? ham_hold[17:16] : p.data[1:0], ham_hold[15:0]};
            C_GREEN: ham_next = {ham_hold[23:16], p.data[7:2], p.keep_low ? ham_hold[9:8] : p.data[1:0], ham_hold[7:0]};
            C_HALF:  ham_next = {1'b0, base[23:17], 1'b0, base[15:9], 1'b0, base[7:1]};
            default: ;
        endcase
    end
    always_ff @(posedge clk)
        if (rst) begin rgb <= '0; ham_hold <= '0; end
        else begin
            ham_hold <= ham_next;
            rgb <= p.sprite ? join_halves(q_hi_spr[11:0], q_lo_spr) : border_black && !p.show ? '0 : ham_next;
        end

    // Controller counters. Two low bits come from the pins, six are counted.
    logic [15:0] joy [2];
    always_ff @(posedge clk)
        if (rst) begin joy[0] <= '0; joy[1] <= '0; end
        else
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

    always_ff @(posedge clk)
        if (rst) begin
            con0 <= '0; con1 <= '0; con2 <= '0; con3 <= 16'h0C00; con4 <= 16'h0011; fmode <= '0;
            clxcon <= '0; clxcon2 <= '0; diw_high <= '0; diw_high_on <= 1'b0; diw_h0 <= '0; diw_h1 <= '0;
        end else begin
            if (early && wa == R_BPLCON4) con4 <= wd;
            if (we)
                case (wa)
                    R_BPLCON0: con0 <= wd;
                    R_BPLCON1: con1 <= wd;
                    R_BPLCON2: con2 <= wd;
                    R_BPLCON3: con3 <= wd;
                    R_FMODE:   fmode <= wd;
                    R_CLXCON:  begin clxcon <= wd; clxcon2 <= '0; end
                    R_CLXCON2: clxcon2 <= wd[7:0];
                    R_DIWSTRT: begin diw_h0 <= wd[7:0]; diw_high_on <= 1'b0; end
                    R_DIWSTOP: begin diw_h1 <= wd[7:0]; diw_high_on <= 1'b0; end
                    R_DIWHIGH: begin diw_high <= wd; diw_high_on <= 1'b1; end
                    default: ;
                endcase
        end

    always_comb
        case (rga)
            R_CLXDAT:   reg_dout = {1'b1, clxdat};
            R_JOY0DAT:  reg_dout = joy[0];
            R_JOY1DAT:  reg_dout = joy[1];
            R_DENISEID: reg_dout = 16'h00F8;
            default:    reg_dout = rga[8:6] == 3'b110 && con2[8] ?
                                   con3[9] ? {4'd0, q_lo_cpu} : {q_hi_cpu[12], 3'd0, q_hi_cpu[11:0]} : '0;
        endcase
    wire unused = &{1'b0, con0, con2, con3, fmode, clxcon2[5:2], diw_high, q_hi_pf[12], q_hi_spr[12]};
endmodule
