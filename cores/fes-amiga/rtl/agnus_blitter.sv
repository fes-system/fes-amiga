// SPDX-License-Identifier: GPL-3.0-or-later
// The blitter. It takes one step per bus slot:
//
//   set-up    three steps after the write to BLTSIZE; only the first one
//             goes by without regard to the bus
//   words     A, B, C, D. A disabled channel's step is left out, except that
//             A leaves an idle step, and so does C when there is no D. Fill
//             mode with D but without C adds an idle step at the end
//   end       one step that waits for nothing
//   last D    the last word goes out when the busy flag has already fallen
//
// The D step writes the word before the current one, so it is idle in the
// first word. Idle steps need a slot that no DMA channel owns but leave it to
// the CPU.
//
// A line takes a row of two words per pixel, which have no D step: the C step
// of the first word reads the picture and that of the second writes it back.
module agnus_blitter
    import amiga_pkg::*;
(
    input  logic        clk, rst,
    input  chipset_t    chipset,       // constant
    input  logic        phase0,        // first clock of a slot
    input  logic        cck_end,
    input  logic        enable,        // DMAEN and BLTEN
    input  rga_t        rga,
    input  logic        reg_we,
    input  logic [15:0] cdb,
    output logic        run,           // has a step for the current slot
    output logic        need_slot,     // which has to wait for a slot without DMA
    output logic        need_bus,      // and accesses memory in it
    input  logic        step,          // the step executes in this slot (held to cck_end)
    output rga_t        dest,          // register an A, B or C fetch loads
    output logic        mem_we,        // the access is a D write
    output logic        doff,          // which drives no data (ECS)
    output logic [20:1] addr,
    output logic [15:0] dout,
    output logic        busy, zero,    // flags in DMACONR
    output logic        cop_busy,      // and the busy flag as the Copper sees it
    output logic        done           // one-clock interrupt pulse
);
    typedef enum logic [3:0] {
        S_OFF, S_SETUP1, S_SETUP2, S_SETUP3, S_A, S_B, S_C, S_D, S_FILL, S_END, S_LAST_D
    } state_t;
    state_t state, next;

    logic [15:0] con0, fwm, lwm, adat, bdat, cdat, aold, bold, bhold, dhold;
    logic [15:0] amod, bmod, cmod, dmod;
    logic [20:1] apt, bpt, cpt, dpt;
    logic [3:0]  ash, bsh;
    logic        efe, ife, fci, desc, line, sign, sud, sul, aul, sing, con1_7;
    assign doff = con1_7 && !line;     // in line mode the bit has no meaning
    logic [11:1] width, wcnt;          // words, and 0 stands for 2048
    logic [15:1] rows, size_v;         // 0 stands for 32768
    logic        first_col, d_last, d_valid, dot_drawn, fcarry;
    logic        compute, word_first, word_last;      // a word waits for the data path
    wire         use_a = con0[11], use_b = con0[10], use_c = con0[9], use_d = con0[8];
    wire [7:0]   lf = con0[7:0];
    wire         fill = (efe | ife) & ~line;
    wire         last_col = wcnt == 11'd1;
    wire         last_row = rows == 15'd1;
    wire         last_word = last_col && last_row;

    // Sequence. --------------------------------------------------------------
    wire  has_d = use_d && !line;
    logic word_done;                   // this step is the last one of a word
    wire  finish = word_done && last_word;
    always_comb begin
        next = state; word_done = 1'b0;
        case (state)
            S_SETUP1: next = S_SETUP2;
            S_SETUP2: next = S_SETUP3;
            S_SETUP3: next = S_A;
            S_A:      next = use_b ? S_B : (use_c || !has_d) ? S_C : S_D;
            S_B:      next = (use_c || !has_d) ? S_C : S_D;
            S_C:      begin next = S_D; word_done = !has_d; end
            S_D:      begin next = S_FILL; word_done = !fill || use_c; end
            S_FILL:   word_done = 1'b1;
            S_END:    next = has_d ? S_LAST_D : S_OFF;
            S_LAST_D: next = S_OFF;
            default: ;
        endcase
        if (word_done) next = last_word ? S_END : S_A;
    end

    // A line ignores the enable bits of channels A and D: there is nothing to
    // read for A, and what channel C reads is written back. Single-dot mode
    // writes only the first pixel of each row.
    typedef enum logic [2:0] {OP_NONE, OP_A, OP_B, OP_C, OP_D} op_t;
    op_t op;
    always_comb begin
        op = OP_NONE;
        case (state)
            S_A:      if (use_a && !line) op = OP_A;
            S_B:      op = OP_B;
            S_C:      if (use_c) op = !line || !last_col ? OP_C : sing && dot_drawn ? OP_NONE : OP_D;
            S_D:      if (d_valid) op = OP_D;
            S_LAST_D: op = OP_D;
            default: ;
        endcase
    end

    // The busy flag falls as the last step of the last word begins. The Copper
    // notices two slots later, as with the beam position, and the interrupt
    // comes at the end of that slot.
    logic       busy_q;
    logic [2:0] busy_d;
    assign busy     = busy_q && !(step && finish);
    assign cop_busy = busy_d[1];

    assign run       = state != S_OFF && enable;
    assign need_slot = state != S_SETUP1 && state != S_END;
    assign need_bus  = op != OP_NONE;
    assign mem_we    = op == OP_D;
    assign dout      = dhold;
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

    // Data path, evaluated in phase 0 of the slot after the last source. -----
    logic [15:0] a_masked, a_sh, b_in, ab_fn, d_fn;
    logic [31:0] a_wide, b_wide;
    logic        fc;
    always_comb begin
        a_masked = adat & (word_first || line ? fwm : 16'hFFFF) & (word_last && !line ? lwm : 16'hFFFF);
        a_wide = desc && !line ? ({a_masked, aold} << ash) : ({aold, a_masked} >> ash);
        a_sh   = line ? (a_masked >> ash) : desc ? a_wide[31:16] : a_wide[15:0];
        // The line texture is bit BSH of BLTBDAT.
        b_in   = line ? {16{bdat[bsh]}} : bhold;
        ab_fn  = '0;
        for (int i = 0; i < 16; i++) ab_fn[i] = lf[{a_sh[i], b_in[i], cdat[i]}];
        fc = fcarry; d_fn = ab_fn;
        if (fill)
            for (int i = 0; i < 16; i++) begin
                d_fn[i] = efe ? (fc ^ ab_fn[i]) : (fc | ab_fn[i]);      // exclusive wins
                fc = fc ^ ab_fn[i];
            end
    end
    // B is shifted as it arrives.
    always_comb b_wide = desc ? ({cdb, bold} << bsh) : ({bold, cdb} >> bsh);

    function automatic logic [20:1] bump(input logic [20:1] p, input logic last, input logic [15:0] mod, input logic down);
        logic [20:1] d;
        d = 20'd1 + (last ? {{5{mod[15]}}, mod[15:1]} : 20'd0);
        bump = down ? p - d : p + d;
    endfunction
    function automatic logic [20:1] addmod(input logic [20:1] p, input logic [15:0] mod, input logic neg);
        logic [20:1] d;
        d = {{5{mod[15]}}, mod[15:1]};
        addmod = neg ? p - d : p + d;
    endfunction

    // Line stepping. SUD: the major axis is X. The minor step happens while
    // the error term is not negative. In a row of one word, which draws no
    // useful line, the pointer does not follow X and the error term stays.
    logic x_step, x_left, y_step, y_up;
    logic [20:1] c_line;
    logic [3:0]  ash_line;
    always_comb begin
        x_step = sud | ~sign;  x_left = sud ? aul : sul;
        y_step = ~sud | ~sign; y_up   = sud ? sul : aul;
        ash_line = ash; c_line = cpt;
        if (x_step) begin
            ash_line = x_left ? ash - 4'd1 : ash + 4'd1;
            if (!first_col && x_left && ash == 4'd0)   c_line = c_line - 20'd1;
            if (!first_col && !x_left && ash == 4'd15) c_line = c_line + 20'd1;
        end
        if (y_step) c_line = addmod(c_line, cmod, y_up);
    end
    wire [15:0] apt_line = {apt[15:1], 1'b0} + (sign ? {bmod[15:1], 1'b0} : {amod[15:1], 1'b0});

    task automatic start();
        state <= S_SETUP1; busy_q <= 1'b1; zero <= 1'b1;
        first_col <= 1'b1; d_valid <= 1'b0; aold <= '0; bold <= '0;
        fcarry <= fci; dot_drawn <= 1'b0; compute <= 1'b0;
    endtask

    always_ff @(posedge clk) begin
        done <= 1'b0;
        if (rst) begin
            state <= S_OFF; busy_q <= 1'b0; busy_d <= '0; zero <= 1'b1; compute <= 1'b0;
            con0 <= '0; {efe, ife, fci, desc, line, sign, sud, sul, aul, sing, con1_7} <= '0;
            ash <= '0; bsh <= '0; fwm <= '1; lwm <= '1; adat <= '0; bdat <= '0; cdat <= '0;
            aold <= '0; bold <= '0; bhold <= '0; dhold <= '0;
            amod <= '0; bmod <= '0; cmod <= '0; dmod <= '0; apt <= '0; bpt <= '0; cpt <= '0; dpt <= '0;
            width <= '0; wcnt <= '0; rows <= '0; size_v <= '0; first_col <= 1'b1; d_last <= 1'b0; d_valid <= 1'b0;
            dot_drawn <= 1'b0; fcarry <= 1'b0; word_first <= 1'b0; word_last <= 1'b0;
        end else begin
            if (compute && phase0) begin
                compute <= 1'b0;
                dhold   <= d_fn;
                if (d_fn != 0) zero <= 1'b0;
                if (!line) begin
                    aold   <= a_masked;
                    d_last <= word_last;
                    fcarry <= word_last ? fci : fc;
                end
            end

            if (cck_end) begin
                busy_d <= {busy_d[1:0], busy};
                done   <= busy_d[2] && !busy_d[1];
                if (step) begin
                    state <= next;
                    case (op)
                        OP_A: apt <= bump(apt, last_col, amod, desc);
                        OP_B: if (!line) bpt <= bump(bpt, last_col, bmod, desc);
                        OP_C: if (!line) cpt <= bump(cpt, last_col, cmod, desc);
                        OP_D: if (!line) dpt <= bump(dpt, d_last, dmod, desc);
                        default: ;
                    endcase
                    if (word_done) begin
                        compute    <= !line || !last_col || first_col;
                        word_first <= first_col;
                        word_last  <= last_col;
                        d_valid    <= use_d;
                        first_col  <= last_col;
                        wcnt       <= last_col ? width : wcnt - 11'd1;
                        if (last_col) rows <= rows - 15'd1;
                        if (last_col && line) begin
                            if (use_a && !first_col) begin apt[15:1] <= apt_line[15:1]; sign <= apt_line[15]; end
                            ash <= ash_line; bsh <= bsh - 4'd1;
                            cpt <= c_line; dpt <= c_line;
                            if (use_b) bpt <= addmod(bpt, bmod, 1'b0);
                            dot_drawn <= ~y_step;
                        end
                    end
                    if (finish) busy_q <= 1'b0;
                end
                if (reg_we)
                    case (rga)
                        R_BLTCON0: begin con0 <= cdb; ash <= cdb[15:12]; end
                        R_BLTCON1: begin
                            bsh <= cdb[15:12];
                            {sign, efe, ife, fci, desc, line} <= {cdb[6], cdb[4], cdb[3], cdb[2], cdb[1], cdb[0]};
                            {sud, sul, aul, sing} <= cdb[4:1];
                            con1_7 <= cdb[7] && chipset >= ECS;
                        end
                        R_BLTAFWM: fwm <= cdb;
                        R_BLTALWM: lwm <= cdb;
                        R_BLTAPTH: apt[20:16] <= cdb[4:0];
                        R_BLTAPTL: apt[15:1]  <= cdb[15:1];
                        R_BLTBPTH: bpt[20:16] <= cdb[4:0];
                        R_BLTBPTL: bpt[15:1]  <= cdb[15:1];
                        R_BLTCPTH: cpt[20:16] <= cdb[4:0];
                        R_BLTCPTL: cpt[15:1]  <= cdb[15:1];
                        R_BLTDPTH: dpt[20:16] <= cdb[4:0];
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
                            width <= {4'd0, cdb[5:0] == 0, cdb[5:0]}; wcnt <= {4'd0, cdb[5:0] == 0, cdb[5:0]};
                            rows <= {4'd0, cdb[15:6] == 0, cdb[15:6]};
                            start();
                        end
                        // ECS: longer and wider blits, and the minterms by themselves.
                        R_BLTCON0L: if (chipset >= ECS) con0[7:0] <= cdb[7:0];
                        R_BLTSIZV:  if (chipset >= ECS) size_v <= cdb[14:0];
                        R_BLTSIZH:  if (chipset >= ECS) begin
                            width <= cdb[10:0]; wcnt <= cdb[10:0]; rows <= size_v;
                            start();
                        end
                        default: ;
                    endcase
            end
        end
    end
endmodule
