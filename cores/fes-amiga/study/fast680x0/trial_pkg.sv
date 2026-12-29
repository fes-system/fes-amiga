// SPDX-License-Identifier: GPL-3.0-or-later
// Types of the trial 680x0 pipeline (a design study; not a complete processor).
package trial_pkg;
    typedef enum logic [4:0] {A_MOVE, A_ADD, A_SUB, A_CMP, A_AND, A_OR, A_EOR, A_NOT, A_NEG, A_EXTW, A_EXTL, A_EXTBL, A_SWAP,
        A_LSL, A_LSR, A_ASR, A_ROL, A_ROR, A_BTST, A_BCHG, A_BCLR, A_BSET, A_SCC, A_DBCC, A_MULU, A_MULS, A_MULL, A_DIVL, A_MULLS} alu_t;
    typedef enum logic [1:0] {S_REG, S_IMM, S_MEM, S_AG} src_t;      // S_AG: the address adder's result
    typedef enum logic [2:0] {B_NONE, B_COND, B_ALWAYS, B_IND, B_DBCC} br_t;
    localparam logic [4:0] TMP = 5'd16;
    typedef struct packed {
        logic        bv; logic [2:0] base; logic pcrel;              // address: An, or PC, or nothing
        logic        xv; logic [3:0] idx; logic xw; logic [1:0] scale;
        logic [31:0] disp;
        logic        upd, post; logic [2:0] ua;                      // An changes in AG; post: by adding inc after use
        logic [2:0]  inc;
        logic        ld, st;
        logic [1:0]  sz;                                             // 0 byte, 1 word, 2 long
        alu_t        op;
        src_t        a; logic [4:0] ra; logic asx;                   // asx: word operand is sign-extended to a long
        src_t        b; logic [4:0] rb;
        logic        wr; logic [4:0] rd; logic wl;                   // wl: writes all 32 bits
        logic        fl, flx;                                        // sets flags; X too
        logic [31:0] imm;
        br_t         br; logic [3:0] cc;
        logic        call, ret;
        logic        halt;
    } uop_t;
    // Words in an instruction, from its first word alone. Bit 3: an index word follows, which may ask for more.
    function automatic logic [1:0] ea_words(input logic [5:0] ea, input logic l);
        case (ea[5:3])
            3'd5, 3'd6: ea_words = 2'd1;
            3'd7: case (ea[2:0]) 3'd1: ea_words = 2'd2; 3'd4: ea_words = l ? 2'd2 : 2'd1; 3'd0, 3'd2, 3'd3: ea_words = 2'd1; default: ea_words = 2'd0; endcase
            default: ea_words = 2'd0;
        endcase
    endfunction
    function automatic logic [3:0] predecode(input logic [15:0] w);
        logic [2:0] n; logic ix; logic [5:0] ea;
        ea = w[5:0]; n = 3'd1; ix = ea[5:3] == 3'd6 || ea == 6'o73;
        case (w[15:12])
            4'h0: if (w[8] || w[11:8] == 4'h8) n = 3'd1 + 3'(!w[8]) + 3'(ea_words(ea, 1'b0));
                  else n = 3'd2 + 3'(w[7:6] == 2'd2) + 3'(ea_words(ea, 1'b0));
            4'h1, 4'h2, 4'h3: begin
                n = 3'd1 + 3'(ea_words(ea, w[13:12] == 2'd2)) + 3'(ea_words({w[8:6], w[11:9]}, 1'b0));
                ix = ix || w[8:6] == 3'd6;
            end
            4'h4: casez (w[11:0])
                12'b1110_0101_0???: begin n = 3'd2; ix = 1'b0; end                         // LINK
                12'b1110_0111_101?: begin n = 3'd2; ix = 1'b0; end                         // MOVEC
                12'b1110_01??_????: begin n = 3'd1; ix = 1'b0; end
                12'b1000_1???_????, 12'b1000_01??_????, 12'b1001_????_????:
                    if (ea[5:3] == 3'd0) begin n = 3'd1; ix = 1'b0; end
                    else n = 3'd1 + 3'(ea_words(ea, 1'b0));
                12'b1100_????_????: n = 3'd2 + 3'(ea_words(ea, 1'b1));                      // MUL.L, DIV.L, MOVEM from memory
                default: n = 3'd1 + 3'(ea_words(ea, w[7:6] == 2'd2));
            endcase
            4'h5: if (w[7:3] == 5'b11001) n = 3'd2; else n = 3'd1 + 3'(ea_words(ea, 1'b0));
            4'h6: begin n = w[7:0] == 8'h00 ? 3'd2 : w[7:0] == 8'hFF ? 3'd3 : 3'd1; ix = 1'b0; end
            4'h7: begin n = 3'd1; ix = 1'b0; end
            4'hE: begin n = 3'd1; ix = 1'b0; end
            default: n = 3'd1 + 3'(ea_words(ea, w[7:6] == 2'd2 || (w[8:6] == 3'd7 && w[15:12] != 4'h8 && w[15:12] != 4'hC)));
        endcase
        // MOVEM to memory has a mask word
        if (w[15:7] == 9'b0100_1000_1 && ea[5:3] != 3'd0) begin n = 3'd2 + 3'(ea_words(ea, 1'b0)); end
        predecode = {ix, n};
    endfunction
endpackage
