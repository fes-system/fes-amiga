// SPDX-License-Identifier: GPL-3.0-or-later
// Fetch: 16 KiB four-way cache with the instruction lengths beside the words, 512-entry branch cache, return stack,
// and a queue of 16 words.
//   A  the fetch address is at the RAMs   B  tags and branch cache compare; a predicted branch redirects A
//   C  way select, and into the queue
module trial_front import trial_pkg::*; #(parameter logic [31:0] RESET_PC = 32'h07000000, parameter bit PREDICT = 1'b1) (
    input  logic        clk, rst,
    input  logic        redirect, input logic [31:1] redirect_pc,
    input  logic        restore,                                    // the return stack's pointer, too
    input  logic [2:0]  ras_restore, input logic ras_push, input logic [31:1] ras_ret,
    // The window: a whole instruction in registers, the lengths assuming short index words. ID drops it, shifts its
    // extension words or, for a long index word, has it read again with the right length.
    output logic        win_v, output logic [15:0] win_op, output logic [15:0] win_x [5], output logic [3:0] win_pre, output logic [2:0] win_len,
    output logic [5:0]  win_mark,                                    // a predicted branch ends at this word
    output logic [31:1] mark_target, output logic [1:0] mark_ctr, output logic mark_taken,
    input  logic        drop, skip, input logic [1:0] skip_n, input logic redo, input logic [2:0] redo_len, input logic take_mark,
    // Learning, from retired branches.
    input  logic        learn, input logic [31:1] learn_pc, learn_target, input logic [1:0] learn_kind, learn_ctr,
    // Line reads.
    output logic        mreq, output logic [31:5] maddr, input logic mack, input logic mvalid, input logic [63:0] mdata
);
    typedef struct packed {logic v; logic [31:3] pc; logic [1:0] first;} fetch_t;
    logic [31:1] fpc; logic va;
    fetch_t b, c;
    logic go, miss, refilling;
    // RAMs --------------------------------------------------------------------------------
    logic [79:0] way [4]; logic [20:0] tag [4]; logic [3:0] hit;
    logic fill_we; logic [1:0] fill_beat, victim; logic [31:5] fill_line; logic [79:0] fill_data; logic tag_we; logic tag_v;
    for (genvar i = 0; i < 4; i++) begin : g
        trial_ram #(9, 40) even (.clk, .we(fill_we && victim == 2'(i)), .wa({fill_line[11:5], fill_beat}), .wd(fill_data[79:40]), .ra(fpc[11:3]), .q(way[i][79:40]));
        trial_ram #(9, 40) odd  (.clk, .we(fill_we && victim == 2'(i)), .wa({fill_line[11:5], fill_beat}), .wd(fill_data[39:0]), .ra(fpc[11:3]), .q(way[i][39:0]));
        trial_ram #(7, 21) tags (.clk, .we(tag_we && victim == 2'(i)), .wa(fill_line[11:5]), .wd({tag_v, fill_line[31:12]}), .ra(fpc[11:5]), .q(tag[i]));
        assign hit[i] = tag[i] == {1'b1, b.pc[31:12]};
    end
    // Branch cache: one entry for eight bytes of code. Kind 0 nothing, 1 branch, 2 call, 3 return.
    typedef struct packed {logic [7:0] tag; logic [31:1] target; logic [1:0] at, kind, ctr;} btb_t;
    btb_t be; logic bhit, btaken; logic [31:1] ras [8]; logic [2:0] rp, rp_n; logic [31:1] btarget;
    trial_ram #(9, $bits(btb_t)) btb (.clk, .we(learn), .wa(learn_pc[11:3]), .wd({learn_pc[19:12], learn_target, learn_pc[2:1], learn_kind, learn_ctr}),
        .ra(fpc[11:3]), .q(be));
    assign bhit = PREDICT && b.v && be.kind != 0 && be.tag == b.pc[19:12] && be.at >= b.first;
    assign btaken = bhit && be.ctr[1];
    assign btarget = be.kind == 2'd3 ? ras[rp] : be.target;
    // A to C ------------------------------------------------------------------------------
    logic c_mark, c_taken; logic [1:0] c_at, c_ctr; logic [31:1] c_target; logic [3:0] c_hit; logic [79:0] c_way [4];
    logic [4:0] cnt;
    assign go = cnt + 5'({b.v, 2'b00}) + 5'({c.v, 2'b00}) <= 5'd12;
    wire c_miss = c.v && c_hit == 0;
    assign va = go && !miss && !c_miss;
    always_ff @(posedge clk) begin
        if (va) fpc <= {fpc[31:3] + 29'd1, 2'b00};
        b <= '{v: va, pc: fpc[31:3], first: fpc[2:1]};
        if (btaken) begin fpc <= btarget; b.v <= 1'b0; end
        c <= b; c_hit <= hit; for (int i = 0; i < 4; i++) c_way[i] <= way[i];
        c_mark <= bhit; c_taken <= btaken; c_at <= be.at; c_ctr <= be.ctr; c_target <= btarget;
        if (btaken && be.kind == 2'd2) begin ras[rp - 3'd1] <= {b.pc, be.at} + 31'd1; rp <= rp - 3'd1; end
        if (btaken && be.kind == 2'd3) rp <= rp + 3'd1;
        if (c_miss || miss) begin b.v <= 1'b0; c.v <= 1'b0; end
        if (c_miss) begin fpc <= {c.pc, c.first}; miss <= 1'b1; end
        if (tag_we && tag_v) miss <= 1'b0;
        if (redirect) begin fpc <= redirect_pc; b.v <= 1'b0; c.v <= 1'b0; 
            if (restore) rp <= ras_restore; else if (ras_push) rp <= rp - 3'd1;
            if (ras_push) ras[restore ? ras_restore : rp - 3'd1] <= ras_ret;
            if (!refilling) miss <= 1'b0; end
        if (rst) begin fpc <= RESET_PC[31:1]; b.v <= 1'b0; c.v <= 1'b0; miss <= 1'b0; rp <= '0; end
    end
    // Refill: four beats of eight bytes, each a clock in the length decoder first.
    logic asked; logic [1:0] beat; logic [63:0] beat_q; logic beat_v, last_q;
    always_comb for (int k = 0; k < 4; k++) fill_data[79 - 20 * k -: 20] = {predecode(beat_q[63 - 16 * k -: 16]), beat_q[63 - 16 * k -: 16]};
    assign mreq = refilling && !asked; assign maddr = fill_line;
    logic [1:0] fb; assign fill_beat = fb; assign fill_we = beat_v;
    assign tag_we = (beat_v && last_q) || (refilling && !asked); assign tag_v = beat_v;
    always_ff @(posedge clk) begin
        beat_q <= mdata; beat_v <= mvalid; fb <= beat; last_q <= beat == 2'd3;
        if (c_miss && !refilling && !redirect) begin refilling <= 1'b1; asked <= 1'b0; beat <= '0; fill_line <= c.pc[31:5]; victim <= victim + 2'd1; end
        if (mreq && mack) asked <= 1'b1;
        if (mvalid) beat <= beat + 2'd1;
        if (beat_v && last_q) refilling <= 1'b0;
        if (c_miss && refilling) ;                                // cannot be: miss holds A
        if (rst) begin refilling <= 1'b0; asked <= 1'b0; beat_v <= 1'b0; victim <= '0; end
    end
    // The queue ---------------------------------------------------------------------------
    logic [20:0] q [16]; logic [3:0] hp, tp, win_hp;
    logic [79:0] sel; logic [2:0] nw;
    always_comb begin
        sel = '0; for (int i = 0; i < 4; i++) if (c_hit[i]) sel |= c_way[i];
        nw = c_taken ? 3'(c_at) - 3'(c.first) + 3'd1 : 3'd4 - 3'(c.first);
    end
    wire push = c.v && c_hit != 0;
    // Marks: the branches that the branch cache knows, in order. The queue has a bit where each ends.
    typedef struct packed {logic taken; logic [1:0] ctr; logic [31:1] target;} mark_t;
    mark_t mq [8]; logic [2:0] mh, mt;
    logic forced; logic [2:0] flen, len;
    assign len = forced ? flen : q[hp][18:16];
    wire take = cnt != 0 && cnt >= 5'(len) && (!win_v || drop) && !redo;
    always_ff @(posedge clk) begin
        for (int i = 0; i < 16; i++) begin
            logic [1:0] s; logic [3:0] d; s = 2'(i) - tp[1:0] + c.first; d = 4'(i) - tp;
            if (push && d < 4'(nw)) q[i] <= {c_mark && s == c_at, sel[79 - 20 * s -: 20]};
        end
        if (push) tp <= tp + 4'(nw);
        if (take) begin
            hp <= hp + 4'(len); win_hp <= hp; win_op <= q[hp][15:0]; win_pre <= q[hp][19:16]; win_len <= len; forced <= 1'b0;
            for (int k = 0; k < 5; k++) win_x[k] <= q[hp + 4'(k) + 4'd1][15:0];
            for (int k = 0; k < 6; k++) win_mark[k] <= q[hp + 4'(k)][20];
        end else if (skip) for (int k = 0; k < 5; k++) win_x[k] <= 3'(k) + 3'(skip_n) < 3'd5 ? win_x[3'(k) + 3'(skip_n)] : win_x[k];
        win_v <= take || (win_v && !drop && !redo);
        if (redo) begin hp <= win_hp; forced <= 1'b1; flen <= redo_len; end
        cnt <= cnt + (push ? 5'(nw) : 5'd0) - (take ? 5'(len) : 5'd0) + (redo ? 5'(win_len) : 5'd0);
        if (push && c_mark) begin mq[mt] <= '{taken: c_taken, ctr: c_ctr, target: c_target}; mt <= mt + 3'd1; end
        if (take_mark) mh <= mh + 3'd1;
        if (rst || redirect) begin hp <= '0; tp <= '0; cnt <= '0; mh <= '0; mt <= '0; win_v <= 1'b0; forced <= 1'b0; end
    end
    assign mark_target = mq[mh].target; assign mark_ctr = mq[mh].ctr; assign mark_taken = mq[mh].taken;
endmodule
