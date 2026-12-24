// SPDX-License-Identifier: GPL-3.0-or-later
// The Copper. It takes one step in every second slot, if no fixed DMA channel
// owns that slot. Each instruction word it fetches is one step. A MOVE's second
// fetch puts the destination register on the register address bus, so the data
// goes from RAM to the register in that same slot. A WAIT or SKIP takes two
// more steps without reading memory, which leave the slot to the blitter or the
// CPU. A WAIT evaluates the comparator in the second one and stays there until
// it passes. A SKIP evaluates it one step later than that, while the first word
// of the next instruction is fetched.
//
// A strobe costs two more steps before the first fetch from the new address:
//   written by the Copper  the first goes by even if the slot is taken, the
//                          second needs a free one; both keep the bus
//   written by the CPU     the same, but they leave the bus alone, and if the
//                          strobe is in one of the Copper's own slots that was
//                          the first step already
// The restart at the top of the frame costs one step, in slot 0.
//
// These steps go by, and leave the bus alone, while the Copper's DMA is off.
// The location register is read by the first fetch itself, so a new COPxLC still
// counts until then (photos: vAmigaTS vblank1, vblank3, lc2).
module agnus_copper
    import amiga_pkg::*;
(
    input  logic        clk, rst,
    input  chipset_t    chipset,       // constant
    input  logic        cck_end,
    input  logic        enable,        // DMAEN and COPEN
    input  logic [7:0]  hpos, last_slot,
    input  logic [7:0]  vpos,
    input  logic        restart,       // last slot of the frame
    input  logic        turn,          // this is one of the Copper's slots
    input  logic        blit_busy,
    input  rga_t        rga,
    input  logic        reg_we,
    input  logic [15:0] cdb,
    output logic        active,        // has a step to take
    output logic        fetch,         // and it occupies the bus
    output logic        no_wait,       // and it goes by even if it cannot have the slot
    input  logic        step,          // takes it in this slot (held to cck_end)
    input  logic        lost,          // but without the bus: the word is lost
    output rga_t        dest,          // register the fetched word goes to
    output logic [20:1] pc
);
    typedef enum logic [3:0] {
        S_HALT, S_JUMP1, S_JUMP2, S_QUIET1, S_QUIET2, S_FETCH1, S_FETCH2, S_DECODE, S_WAIT, S_SKIP
    } state_t;
    state_t state;
    logic [20:1] lc1, lc2;
    logic [15:0] ir1, ir2;
    logic [20:1] pc_q;
    logic        danger, skip, skip_cmp, target, load;
    wire  [15:0] word = lost ? 16'hFFFE : cdb;      // an instruction without effect

    wire   jump    = state == S_JUMP1 || state == S_JUMP2 || state == S_QUIET1 || state == S_QUIET2;
    assign fetch   = enable && (state == S_FETCH1 || state == S_FETCH2 || state == S_JUMP1 || state == S_JUMP2);
    assign no_wait = state == S_JUMP1 || state == S_QUIET1;
    assign active  = state != S_HALT && (enable || jump);
    assign pc      = !load ? pc_q : target ? lc2 : lc1;

    // Register protection: 40-7E only with CDANG. Below 40 never with OCS, and
    // with CDANG too since ECS (vAmigaTS halt4).
    wire legal = ir1[8:1] >= 8'h40 || (danger && (ir1[8:1] >= 8'h20 || chipset >= ECS));
    wire is_move = ~ir1[0];
    always_comb begin
        dest = R_NONE;
        if (state == S_FETCH1) dest = R_COPINS;
        else if (state == S_FETCH2) dest = !is_move ? R_COPINS : (legal && !skip) ? ir1[8:1] : R_NONE;
    end

    // Beam comparison: V7 is always compared, the rest through the mask. The
    // position compared is two slots ahead of the slot chart. It wraps two slots
    // early too, while the line number still changes with slot 0.
    wire [7:0]  h_now  = hpos >= last_slot - 8'd1 ? hpos - last_slot + 8'd1 : hpos + 8'd2;
    wire [14:0] beam   = {vpos, h_now[7:1]};
    wire [14:0] mask   = {1'b1, ir2[14:1]};
    wire        passed = (beam & mask) >= (ir1[15:1] & mask);
    wire        cond   = passed && (ir2[15] || !blit_busy);

    always_ff @(posedge clk) begin
        if (rst) begin
            state <= S_HALT; pc_q <= '0; lc1 <= '0; lc2 <= '0;
            ir1 <= '0; ir2 <= '0; danger <= 1'b0; skip <= 1'b0;
            skip_cmp <= 1'b0; target <= 1'b0; load <= 1'b0;
        end else if (cck_end) begin
            if (step)
                case (state)
                    S_JUMP1:  state <= S_JUMP2;
                    S_QUIET1: state <= S_QUIET2;
                    S_JUMP2, S_QUIET2: begin load <= 1'b1; state <= S_FETCH1; end
                    S_FETCH1: begin
                        ir1 <= word; pc_q <= pc + 20'd1; load <= 1'b0; state <= S_FETCH2;
                        if (skip_cmp) skip <= cond;
                        skip_cmp <= 1'b0;
                    end
                    S_FETCH2: begin
                        pc_q <= pc + 20'd1;
                        if (is_move) begin
                            // An illegal destination stops the Copper even when skipped.
                            state <= legal ? S_FETCH1 : S_HALT;
                            skip  <= 1'b0;
                        end else begin
                            ir2   <= word;
                            state <= S_DECODE;
                        end
                    end
                    S_DECODE: state <= ir2[0] ? S_SKIP : S_WAIT;
                    S_WAIT: if (cond) begin state <= S_FETCH1; skip <= 1'b0; end
                    S_SKIP: begin skip_cmp <= 1'b1; state <= S_FETCH1; end
                    default: ;
                endcase
            if (reg_we)
                case (rga)
                    R_COP1LCH: lc1[20:16] <= cdb[4:0];
                    R_COP1LCL: lc1[15:1]  <= cdb[15:1];
                    R_COP2LCH: lc2[20:16] <= cdb[4:0];
                    R_COP2LCL: lc2[15:1]  <= cdb[15:1];
                    R_COPCON:  danger     <= cdb[1];
                    default: ;
                endcase
            // The strobes act on reads as well as writes.
            if (rga == R_COPJMP1 || rga == R_COPJMP2) begin
                target <= rga == R_COPJMP2;
                state  <= step && state == S_FETCH2 ? S_JUMP1 : turn ? S_QUIET2 : S_QUIET1;
                skip   <= 1'b0; skip_cmp <= 1'b0;
            end
            if (restart) begin
                target <= 1'b0; state <= S_JUMP2; skip <= 1'b0; skip_cmp <= 1'b0;
            end
        end
    end
endmodule
