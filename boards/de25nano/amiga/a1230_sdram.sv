// SPDX-License-Identifier: GPL-3.0-or-later
// The processor card's 64 MiB of fast RAM: all of the DE25-Nano's second SDRAM chip, an ISSI
// IS42VM16320G-6 as the first. The two share every pin but chip select, and a1200_sdram.sv
// has the first and the pins. This module gives it commands for the clocks that are left over,
// so the machine's own accesses stay where they are.
//
// A read is a burst of eight words, a whole line for the 68030's caches, and starts with the long
// word that the processor waits for. The line stays in registers until the next read. A write is
// one long word, in two commands, and the processor goes on while it is under way.
//
//   clock    0    2    5 to 12              8       10      12      14
//   read     ACT  RD   eight words leave    long words in fast_line
//
// slot_step counts the 24 clocks of a colour clock as in a1200_sdram.sv. The chip bus has its
// commands in steps 0 and 2 and its words in 2 to 5 (written) or 5 to 8 (read), and the
// processor's ROM the same from step 12 on. Between two chips that drive the data lines there is
// a clock of rest. The masks of a write also reach words that the other chip sends two
// clocks later. What starts after a step that is not decided yet has to end before it, whatever it
// brings: so a read's command comes in step 14 at the latest, and holds_second keeps the second
// slot free of reads while this module is busy.
//
// Before the processor starts, the whole chip is cleared, 128 long words to an open row, with a
// refresh after each of those. That takes about half a second.
module a1230_sdram #(
    parameter bit CLEAR = 1'b1            // 0 saves a simulation the time
) (
    input  logic        clk3, rst,        // rst: as a1200_sdram's
    input  logic        start,            // the chips had their quiet time after power-up
    output logic        cleared,          // the card may start
    // The card. fast_read, fast_write and what goes with them come on its clock, which has
    // every third edge of clk3 in common; each lasts until the bus cycle ends.
    input  logic        fast_read, fast_write,
    input  logic [25:2] fast_addr,
    input  logic [3:0]  fast_be,
    input  logic [31:0] fast_wdata,
    output logic        fast_hit,         // a read of the line that is there or on its way
    output logic [3:0]  fast_valid,
    output logic [31:0] fast_line [4],
    output logic        fast_taken,
    // a1200_sdram.
    input  logic        still,           // a1200_sdram's closed: start nothing
    output logic        stands,
    input  logic [4:0]  slot_step,
    input  logic        slot_first, slot_first_we, slot_second, slot_second_we,
    input  logic        slot_command,     // it uses the command pins in this clock
    output logic        holds_second,
    output logic        own_go,           // this module does, and select says which chip it is for
    output logic [2:0]  own_command,
    output logic [1:0]  own_ba, own_dqm,
    output logic [12:0] own_a,
    output logic        own_oe,
    output logic [15:0] own_dq,
    input  logic [31:0] in_words          // the last two words from the pins
);
    localparam logic [2:0] C_ACT = 3'b011, C_READ = 3'b101, C_WRITE = 3'b100, C_PRE = 3'b010, C_REF = 3'b001, C_MODE = 3'b000;
    localparam logic [12:0] MODE = 13'h233;           // CAS latency 3, reads of eight words, writes of one
    localparam logic [12:0] EXTENDED_MODE = 13'h000;  // full drive, refresh every bank
    // Every 7.8 us, 663 clocks at 85 MHz. A read or write in the way takes 50 at most.
    localparam logic [9:0]  REFRESH = 10'd600;

    // What the card wants. ----------------------------------------------------------------
    logic        read_q, full;
    logic [25:2] ra, wa;
    logic [31:0] wd;
    logic [3:0]  wbe;
    logic [25:4] tag;
    logic        tag_valid, start_read, wrote;
    logic        long_done;               // both halves of a long word are written
    wire         last = &wa[8:2];         // of the 128 that are cleared together
    always_ff @(posedge clk3) begin
        read_q <= fast_read; ra <= fast_addr;
        fast_hit <= fast_read && tag_valid && tag == fast_addr[25:4];
        if (!cleared) {wa, wd, wbe} <= {rst ? 24'd0 : wa + 24'(long_done), 32'd0, 4'hF};
        else if (!full) {wa, wd, wbe} <= {fast_addr, fast_wdata, fast_be};
        if (rst) {full, fast_taken, tag_valid} <= '0;
        else begin
            if (!fast_write) fast_taken <= 1'b0;
            else if (!full && !fast_taken) {full, fast_taken} <= 2'b11;
            if (wrote) full <= 1'b0;
            if (start_read) begin tag <= ra[25:4]; tag_valid <= 1'b1; end
            else if (full && wa[25:4] == tag) tag_valid <= 1'b0;
        end
    end

    // One thing at a time. ------------------------------------------------------------------
    typedef enum logic [2:0] {S_SETUP, S_IDLE, S_ACT, S_COLUMN, S_WRITE2, S_REST} state_t;
    state_t     state = S_SETUP;
    logic       writing;
    logic [3:0] rest;                     // clocks until the next command
    logic [2:0] setup;
    logic [9:0] since_refresh;
    logic [1:0] first;                    // the long word that the processor waits for
    logic [12:0] lands;                   // [n]: a read's column command was n clocks ago
    wire refresh_due = since_refresh >= REFRESH;
    assign stands = still && state == S_IDLE;
    assign start_read = state == S_IDLE && !still && !refresh_due && !full && read_q && !(tag_valid && tag == ra[25:4]);
    assign long_done = state == S_WRITE2;
    assign holds_second = state != S_IDLE && !writing;

    // Where a column command can go. See above for the steps.
    logic read_fits, write_fits;
    always_comb begin
        read_fits = slot_step <= 5'd14 && !(slot_first && slot_step < (slot_first_we ? 5'd5 : 5'd7)) &&
                    !(slot_step >= 5'd12 && slot_second);
        write_fits = slot_step != 5'd11 && slot_step != 5'd23 &&
                     !(slot_first && slot_step < (slot_first_we ? 5'd6 : 5'd10)) &&
                     !(slot_step >= 5'd12 && slot_second && slot_step < (slot_second_we ? 5'd18 : 5'd22));
    end

    wire [25:2] at = writing ? wa : {tag, first};
    always_comb begin
        own_go = 1'b0; own_command = C_ACT; own_ba = at[12:11]; own_a = at[25:13];
        own_oe = 1'b0; own_dq = wd[31:16]; own_dqm = 2'b00;
        case (state)
            S_SETUP: if (start && rest == 0 && !slot_command && setup != 3'd5) begin
                own_go = 1'b1; own_ba = 2'b00;
                case (setup)
                    3'd0:       begin own_command = C_PRE; own_a = 13'h400; end      // all banks
                    3'd1, 3'd2: own_command = C_REF;
                    3'd3:       begin own_command = C_MODE; own_a = MODE; end
                    default:    begin own_command = C_MODE; own_a = EXTENDED_MODE; own_ba = 2'b10; end
                endcase
            end
            S_IDLE: if (refresh_due && !slot_command && !still) begin own_go = 1'b1; own_command = C_REF; end
            S_ACT:  own_go = !slot_command;
            S_COLUMN: if (rest == 0 && !slot_command && (writing ? write_fits : read_fits)) begin
                own_go = 1'b1; own_command = writing ? C_WRITE : C_READ;
                own_a = {2'b00, !writing, at[10:2], 1'b0};                          // A10: precharge afterwards
                own_oe = writing; own_dqm = writing ? ~wbe[3:2] : 2'b00;
            end
            S_WRITE2: begin
                own_go = 1'b1; own_command = C_WRITE; own_a = {2'b00, cleared || last, at[10:2], 1'b1};
                own_oe = 1'b1; own_dq = wd[15:0]; own_dqm = ~wbe[1:0];
            end
            default: ;
        endcase
    end

    always_ff @(posedge clk3)
        if (rst) begin
            state <= S_SETUP; setup <= '0; rest <= '0; since_refresh <= '0; writing <= 1'b0; wrote <= 1'b0; lands <= '0; fast_valid <= '0;
            cleared <= !CLEAR;
        end else begin
            wrote <= 1'b0;
            if (rest != 0) rest <= rest - 4'd1;
            if (since_refresh != '1) since_refresh <= since_refresh + 10'd1;
            lands <= {lands[11:0], state == S_COLUMN && own_go && !writing};
            case (state)
                S_SETUP: begin
                    since_refresh <= '0;
                    if (own_go) begin setup <= setup + 3'd1; rest <= 4'd8; end
                    if (setup == 3'd5 && rest == 0) state <= S_IDLE;
                end
                S_IDLE: if (!still)
                    if (refresh_due) begin
                        if (own_go) begin since_refresh <= '0; state <= S_REST; rest <= 4'd6; end      // tRFC
                    end else if (full || !cleared) begin writing <= 1'b1; state <= S_ACT; end
                    else if (start_read) begin
                        writing <= 1'b0; state <= S_ACT; first <= ra[3:2]; fast_valid <= '0;
                    end
                S_ACT: if (own_go) begin state <= S_COLUMN; rest <= 4'd1; end                        // tRCD
                S_COLUMN: if (own_go) begin
                    state <= writing ? S_WRITE2 : S_REST; rest <= 4'd11;              // until the line is there
                end
                S_WRITE2: if (cleared || last) begin
                    wrote <= 1'b1; state <= S_REST; rest <= 4'd2;                                    // tWR and tRP
                    if (!cleared) since_refresh <= REFRESH;
                    if (&wa) cleared <= 1'b1;
                end else begin state <= S_COLUMN; rest <= '0; end
                default: if (rest == 0) begin state <= S_IDLE; writing <= 1'b0; end
            endcase
            // The words of a line, two by two. A long word is announced a clock before it is there.
            for (int i = 0; i < 4; i++) begin
                if (lands[4 + 2 * i]) fast_valid[first + 2'(i)] <= 1'b1;
                if (lands[5 + 2 * i]) fast_line[first + 2'(i)] <= in_words;
            end
        end
endmodule
