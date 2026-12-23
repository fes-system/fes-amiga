// SPDX-License-Identifier: GPL-3.0-or-later
// The blitter. One bus slot per step; the step pattern per word depends on
// the enabled channels (Hardware Reference Manual, table 6-2):
//
//   USE  word      tail      USE  word      tail
//   F    A B C D   D         7    B C D -   D
//   E    A B C               6    B C -
//   D    A B D     - D       5    B D -     D
//   C    A B -               4    B - -
//   B    A C D     - D       3    C D -     D
//   A    A C                 2    C -
//   9    A D       - D       1    D -       D
//   8    A -                 0    - -
//
// The D slot writes the word before the current one, so the first word's D
// slot is idle and the last word is written in the tail. Fill mode without
// channel C adds an idle step per word. Line mode takes four steps per pixel:
// -, C, -, D.
//
// Idle steps still need a slot that no DMA channel owns, but leave it to the
// CPU.
module agnus_blitter
    import amiga_pkg::*;
(
    input  logic        clk, rst,
    input  logic        phase0,        // first clock of a slot
    input  logic        cck_end,
    input  logic        enable,        // DMAEN and BLTEN
    input  rga_t        rga,
    input  logic        reg_we,
    input  logic [15:0] cdb,
    output logic        run,           // has a step for the current slot
    output logic        need_bus,      // and that step accesses memory
    input  logic        step,          // the step executes in this slot (held to cck_end)
    output rga_t        dest,          // register an A, B or C fetch loads
    output logic        mem_we,        // the access is a D write
    output logic [18:1] addr,
    output logic [15:0] dout,
    output logic        busy, zero,
    output logic        done           // one-clock interrupt pulse
);
    localparam logic [1:0] START_DELAY = 2'd2;
    typedef enum logic [2:0] {OP_I, OP_A, OP_B, OP_C, OP_D} op_t;

    logic [15:0] con0, fwm, lwm, adat, bdat, cdat, aold, bold, bhold, dhold;
    logic [15:0] amod, bmod, cmod, dmod;
    logic [18:1] apt, bpt, cpt, dpt;
    logic [3:0]  ash, bsh;
    logic        efe, ife, fci, desc, line, sign, sud, sul, aul, sing, dwrite_en;
    logic [5:0]  width, wcnt;
    logic [9:0]  rows;
    logic [2:0]  idx;
    logic [1:0]  start_cnt, tail;      // tail: 0 none, 2 idle then D, 1 D
    logic        first_word, d_last, d_valid, compute, dot_drawn, fcarry;
    wire         use_a = con0[11], use_b = con0[10], use_c = con0[9], use_d = con0[8];
    wire [7:0]   lf = con0[7:0];
    wire         fill = (efe | ife) & ~line;

    // Step table.
    op_t        op;
    logic [2:0] len;
    always_comb begin
        op = OP_I; len = 3'd2;
        if (line) begin
            len = 3'd4;
            case (idx) 3'd1: op = use_c ? OP_C : OP_I; 3'd3: op = OP_D; default: op = OP_I; endcase
        end else begin
            case (con0[11:8])
                4'hF: begin len = 4; case (idx) 0: op = OP_A; 1: op = OP_B; 2: op = OP_C; 3: op = OP_D; default: ; endcase end
                4'hE: begin len = 3; case (idx) 0: op = OP_A; 1: op = OP_B; 2: op = OP_C; default: ; endcase end
                4'hD: begin len = 3; case (idx) 0: op = OP_A; 1: op = OP_B; 2: op = OP_D; default: ; endcase end
                4'hC: begin len = 3; case (idx) 0: op = OP_A; 1: op = OP_B; default: ; endcase end
                4'hB: begin len = 3; case (idx) 0: op = OP_A; 1: op = OP_C; 2: op = OP_D; default: ; endcase end
                4'hA: begin len = 2; case (idx) 0: op = OP_A; 1: op = OP_C; default: ; endcase end
                4'h9: begin len = 2; case (idx) 0: op = OP_A; 1: op = OP_D; default: ; endcase end
                4'h8: begin len = 2; if (idx == 0) op = OP_A; end
                4'h7: begin len = 4; case (idx) 0: op = OP_B; 1: op = OP_C; 2: op = OP_D; default: ; endcase end
                4'h6: begin len = 3; case (idx) 0: op = OP_B; 1: op = OP_C; default: ; endcase end
                4'h5: begin len = 3; case (idx) 0: op = OP_B; 1: op = OP_D; default: ; endcase end
                4'h4: begin len = 3; if (idx == 0) op = OP_B; end
                4'h3: begin len = 3; case (idx) 0: op = OP_C; 1: op = OP_D; default: ; endcase end
                4'h2: begin len = 2; if (idx == 0) op = OP_C; end
                4'h1: begin len = 2; if (idx == 0) op = OP_D; end
                default: len = 2;
            endcase
            if (fill && !use_c) len = len + 3'd1;
        end
        if (op == OP_D && (line ? !dwrite_en : !d_valid)) op = OP_I;
        if (tail != 0) op = tail == 2'd1 ? OP_D : OP_I;
        if (start_cnt != 0) op = OP_I;
    end

    assign run      = busy && enable;
    assign need_bus = run && op != OP_I;
    assign mem_we   = op == OP_D;
    assign dout     = dhold;
    always_comb begin
        dest = R_NONE; addr = dpt;
        case (op)
            OP_A: begin dest = R_BLTADAT; addr = apt; end
            OP_B: begin dest = R_BLTBDAT; addr = bpt; end
            OP_C: begin dest = R_BLTCDAT; addr = cpt; end
            OP_D: dest = R_BLTDDAT;
            default: ;
        endcase
    end

    // Data path, evaluated in phase 0 of the slot after the last source.
    logic [15:0] a_masked, a_sh, b_in, ab_fn, d_fn;
    logic [31:0] a_wide, b_wide;
    logic        fc;
    wire         last_col = wcnt == 6'd1;
    always_comb begin
        a_masked = adat & ((first_word || line) ? fwm : 16'hFFFF) & ((last_col && !line) ? lwm : 16'hFFFF);
        a_wide = desc && !line ? ({a_masked, aold} << ash) : ({aold, a_masked} >> ash);
        a_sh   = line ? (a_masked >> ash) : desc ? a_wide[31:16] : a_wide[15:0];
        // The line texture is bit BSH of BLTBDAT.
        b_in   = line ? {16{bdat[bsh]}} : bhold;
        ab_fn  = '0;
        for (int i = 0; i < 16; i++) ab_fn[i] = lf[{a_sh[i], b_in[i], cdat[i]}];
        fc = fcarry; d_fn = ab_fn;
        if (fill)
            for (int i = 0; i < 16; i++) begin
                d_fn[i] = ife ? (fc | ab_fn[i]) : (fc ^ ab_fn[i]);
                fc = fc ^ ab_fn[i];
            end
    end
    // B is shifted as it arrives.
    always_comb b_wide = desc ? ({cdb, bold} << bsh) : ({bold, cdb} >> bsh);

    function automatic logic [18:1] bump(input logic [18:1] p, input logic last, input logic [15:0] mod, input logic down);
        logic [18:1] d;
        d = 18'd1 + (last ? {{3{mod[15]}}, mod[15:1]} : 18'd0);
        bump = down ? p - d : p + d;
    endfunction
    function automatic logic [18:1] addmod(input logic [18:1] p, input logic [15:0] mod, input logic neg);
        logic [18:1] d;
        d = {{3{mod[15]}}, mod[15:1]};
        addmod = neg ? p - d : p + d;
    endfunction

    wire row_end   = last_col;
    wire blit_end  = row_end && rows == 10'd1;
    wire word_done = step && start_cnt == 0 && tail == 0 && idx == len - 3'd1;

    // Line stepping. SUD: the major axis is X. The minor step happens while
    // the error term is not negative.
    logic x_step, x_left, y_step, y_up;
    logic [18:1] c_line;
    logic [3:0]  ash_line;
    always_comb begin
        x_step = sud | ~sign;  x_left = sud ? aul : sul;
        y_step = ~sud | ~sign; y_up   = sud ? sul : aul;
        ash_line = ash; c_line = cpt;
        if (x_step) begin
            ash_line = x_left ? ash - 4'd1 : ash + 4'd1;
            if (x_left && ash == 4'd0)   c_line = c_line - 18'd1;
            if (!x_left && ash == 4'd15) c_line = c_line + 18'd1;
        end
        if (y_step) c_line = addmod(c_line, cmod, y_up);
    end
    wire [15:0] apt_line = {apt[15:1], 1'b0} + (sign ? {bmod[15:1], 1'b0} : {amod[15:1], 1'b0});

    // Single-dot mode writes only the first pixel of each row.
    assign dwrite_en = use_d && !(sing && dot_drawn);

    always_ff @(posedge clk) begin
        done <= 1'b0;
        if (rst) begin
            busy <= 1'b0; zero <= 1'b1; start_cnt <= '0; tail <= '0; idx <= '0; compute <= 1'b0;
            con0 <= '0; {efe, ife, fci, desc, line, sign, sud, sul, aul, sing} <= '0;
            ash <= '0; bsh <= '0; fwm <= '1; lwm <= '1; adat <= '0; bdat <= '0; cdat <= '0;
            aold <= '0; bold <= '0; bhold <= '0; dhold <= '0;
            amod <= '0; bmod <= '0; cmod <= '0; dmod <= '0; apt <= '0; bpt <= '0; cpt <= '0; dpt <= '0;
            width <= '0; wcnt <= '0; rows <= '0; first_word <= 1'b1; d_last <= 1'b0; d_valid <= 1'b0;
            dot_drawn <= 1'b0; fcarry <= 1'b0;
        end else begin
            if (compute && phase0) begin
                compute <= 1'b0;
                dhold   <= d_fn;
                if (d_fn != 0) zero <= 1'b0;
                if (!line) begin
                    aold    <= a_masked;
                    d_last  <= last_col;
                    fcarry  <= last_col ? fci : fc;
                    first_word <= last_col;
                    wcnt    <= last_col ? width : wcnt - 6'd1;
                    if (last_col) rows <= rows - 10'd1;
                end
            end

            if (cck_end) begin
                if (step) begin
                    if (start_cnt != 0) start_cnt <= start_cnt - 2'd1;
                    else begin
                        case (op)
                            OP_A: apt <= bump(apt, last_col, amod, desc);
                            OP_B: bpt <= bump(bpt, last_col, bmod, desc);
                            OP_C: if (!line) cpt <= bump(cpt, last_col, cmod, desc);
                            OP_D: if (!line) dpt <= bump(dpt, d_last, dmod, desc);
                            default: ;
                        endcase
                        if (tail != 0) begin
                            tail <= tail - 2'd1;
                            if (tail == 2'd1) begin busy <= 1'b0; done <= 1'b1; end
                        end else begin
                            idx <= idx == len - 3'd1 ? 3'd0 : idx + 3'd1;
                            if (line) begin
                                // Sources are in after step 1; compute for the write in step 3.
                                if (idx == 3'd1) compute <= 1'b1;
                                if (idx == 3'd3) begin
                                    if (use_a) apt[15:1] <= apt_line[15:1];
                                    sign <= use_a ? apt_line[15] : sign;
                                    ash <= ash_line; bsh <= bsh - 4'd1;
                                    cpt <= c_line; dpt <= c_line;
                                    dot_drawn <= ~y_step;
                                    rows <= rows - 10'd1;
                                    if (rows == 10'd1) begin busy <= 1'b0; done <= 1'b1; end
                                end
                            end else if (word_done) begin
                                compute <= 1'b1;
                                d_valid <= use_d;
                                if (blit_end) begin
                                    if (!use_d) begin busy <= 1'b0; done <= 1'b1; end
                                    else tail <= (con0[11:8] == 4'hD || con0[11:8] == 4'hB || con0[11:8] == 4'h9) ? 2'd2 : 2'd1;
                                end
                            end
                        end
                    end
                end
                if (reg_we)
                    case (rga)
                        R_BLTCON0: begin con0 <= cdb; ash <= cdb[15:12]; end
                        R_BLTCON1: begin
                            bsh <= cdb[15:12];
                            {sign, efe, ife, fci, desc, line} <= {cdb[6], cdb[4], cdb[3], cdb[2], cdb[1], cdb[0]};
                            {sud, sul, aul, sing} <= cdb[4:1];
                        end
                        R_BLTAFWM: fwm <= cdb;
                        R_BLTALWM: lwm <= cdb;
                        R_BLTAPTH: apt[18:16] <= cdb[2:0];
                        R_BLTAPTL: apt[15:1]  <= cdb[15:1];
                        R_BLTBPTH: bpt[18:16] <= cdb[2:0];
                        R_BLTBPTL: bpt[15:1]  <= cdb[15:1];
                        R_BLTCPTH: cpt[18:16] <= cdb[2:0];
                        R_BLTCPTL: cpt[15:1]  <= cdb[15:1];
                        R_BLTDPTH: dpt[18:16] <= cdb[2:0];
                        R_BLTDPTL: dpt[15:1]  <= cdb[15:1];
                        R_BLTAMOD: amod <= cdb;
                        R_BLTBMOD: bmod <= cdb;
                        R_BLTCMOD: cmod <= cdb;
                        R_BLTDMOD: dmod <= cdb;
                        R_BLTADAT: adat <= cdb;
                        R_BLTBDAT: begin
                            bdat <= cdb; bold <= cdb;
                            bhold <= desc ? b_wide[31:16] : b_wide[15:0];
                        end
                        R_BLTCDAT: cdat <= cdb;
                        R_BLTSIZE: begin
                            width <= cdb[5:0]; wcnt <= cdb[5:0]; rows <= cdb[15:6];
                            busy <= 1'b1; zero <= 1'b1; start_cnt <= START_DELAY; idx <= '0; tail <= '0;
                            first_word <= 1'b1; d_valid <= 1'b0; aold <= '0; bold <= '0;
                            fcarry <= fci; dot_drawn <= 1'b0; compute <= 1'b0;
                        end
                        default: ;
                    endcase
            end
        end
    end
endmodule
