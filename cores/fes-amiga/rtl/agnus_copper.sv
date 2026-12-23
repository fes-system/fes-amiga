// SPDX-License-Identifier: GPL-3.0-or-later
// The Copper. It may only use even slots, and each instruction word it
// fetches takes one of them. A MOVE's second fetch puts the destination
// register on the register address bus, so the data goes from RAM to the
// register in that same slot. A WAIT or SKIP takes two more free slots without
// reading memory: the comparator is evaluated in the last one, and a WAIT stays
// there until it passes.
module agnus_copper
    import amiga_pkg::*;
(
    input  logic        clk, rst,
    input  logic        cck_end,
    input  logic        enable,        // DMAEN and COPEN
    input  logic [7:0]  hpos,
    input  logic [8:0]  vpos,
    input  logic        restart,       // vertical blank restart, one slot
    input  logic        blit_busy,
    input  rga_t        rga,
    input  logic        reg_we,
    input  logic [15:0] cdb,
    output logic        req,           // wants the current slot
    output logic        fetch,         // and will read memory in it
    input  logic        grant,         // owns the current slot (held to cck_end)
    output rga_t        dest,          // register the fetched word goes to
    output logic [18:1] pc
);
    // Slots by which the comparator runs ahead of the slot chart.
    localparam logic [7:0] LEAD = 8'd2;

    typedef enum logic [2:0] {S_HALT, S_JUMP, S_FETCH1, S_FETCH2, S_DECODE, S_WAIT, S_SKIP} state_t;
    state_t state;
    logic [18:1] lc1, lc2;
    logic [15:0] ir1, ir2;
    logic        danger, skip;

    wire even = ~hpos[0];
    assign fetch = state == S_FETCH1 || state == S_FETCH2;
    assign req   = enable && even && state != S_HALT;

    // Register protection: below 40 never (OCS), 40-7E only with CDANG.
    wire legal = ir1[8:1] >= 8'h40 || (danger && ir1[8:1] >= 8'h20);
    wire is_move = ~ir1[0];
    always_comb begin
        dest = R_NONE;
        if (state == S_FETCH1) dest = R_COPINS;
        else if (state == S_FETCH2) dest = !is_move ? R_COPINS : (legal && !skip) ? ir1[8:1] : R_NONE;
    end

    // Beam comparison: V7 is always compared, the rest through the mask.
    wire [7:0]  h_now  = hpos + LEAD;
    wire [14:0] beam   = {vpos[7:0], h_now[7:1]};
    wire [14:0] mask   = {1'b1, ir2[14:1]};
    wire        passed = (beam & mask) >= (ir1[15:1] & mask);
    wire        cond   = passed && (ir2[15] || !blit_busy);

    always_ff @(posedge clk) begin
        if (rst) begin
            state <= S_HALT; pc <= '0; lc1 <= '0; lc2 <= '0;
            ir1 <= '0; ir2 <= '0; danger <= 1'b0; skip <= 1'b0;
        end else if (cck_end) begin
            if (grant)
                case (state)
                    S_JUMP: state <= S_FETCH1;
                    S_FETCH1: begin
                        ir1 <= cdb; pc <= pc + 18'd1; state <= S_FETCH2;
                    end
                    S_FETCH2: begin
                        pc <= pc + 18'd1;
                        if (is_move) begin
                            // An illegal destination stops the Copper even when skipped.
                            state <= legal ? S_FETCH1 : S_HALT;
                            skip  <= 1'b0;
                        end else begin
                            ir2   <= cdb;
                            state <= S_DECODE;
                        end
                    end
                    S_DECODE: state <= ir2[0] ? S_SKIP : S_WAIT;
                    S_WAIT: if (cond) begin state <= S_FETCH1; skip <= 1'b0; end
                    S_SKIP: begin skip <= cond; state <= S_FETCH1; end
                    default: ;
                endcase
            if (reg_we)
                case (rga)
                    R_COP1LCH: lc1[18:16] <= cdb[2:0];
                    R_COP1LCL: lc1[15:1]  <= cdb[15:1];
                    R_COP2LCH: lc2[18:16] <= cdb[2:0];
                    R_COP2LCL: lc2[15:1]  <= cdb[15:1];
                    R_COPCON:  danger     <= cdb[1];
                    default: ;
                endcase
            // The strobes act on reads as well as writes.
            if (rga == R_COPJMP1) begin pc <= lc1; state <= S_JUMP; skip <= 1'b0; end
            if (rga == R_COPJMP2) begin pc <= lc2; state <= S_JUMP; skip <= 1'b0; end
            if (restart)          begin pc <= lc1; state <= S_JUMP; skip <= 1'b0; end
        end
    end
endmodule
