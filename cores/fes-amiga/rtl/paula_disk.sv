// SPDX-License-Identifier: GPL-3.0-or-later
// Paula's disk controller: data separator, sync detector, three-word queue and
// serial write output.
module paula_disk
    import amiga_pkg::*;
(
    input  logic        clk, rst,
    input  logic        ce7, cck_end,     // 7 MHz clock and colour clock
    input  rga_t        rga,
    input  logic        rga_we, rga_dma,
    input  logic        byte_read,        // DSKBYTR read this slot
    input  logic [15:0] cdb,
    input  logic        dma_on,           // DMAEN and DSKEN
    input  logic [15:0] adkcon,
    input  logic        dma_take,         // the next word goes to dma_word, on its way to memory
    output logic [2:0]  dma_req,          // for slots B, 9 and 7
    output logic        dma_write,        // RAM to disk
    output logic [15:0] dma_word,
    output logic [15:0] dskbytr,
    output logic        int_blk, int_syn,
    input  logic        rd_pulse_n,       // flux transitions from the drive
    output logic        wr_data, wr_gate
);
    logic [15:0] dsklen, dsksync, shift;
    logic        active, synced;
    logic [13:0] left;                    // words still to enter the queue
    logic [15:0] queue [3];
    logic [1:0]  count;
    logic [3:0]  bits;
    logic        byte_valid;
    logic [7:0]  byte_data;
    wire fast = adkcon[8], wordsync = adkcon[10];

    assign dma_write = dsklen[14];
    wire reading = active && !dma_write;
    wire writing = active && dma_write;

    // Each of the three places in the queue asks for its own slot of the line.
    // Words move up to the last place, which has the last slot: one word waiting is
    // fetched in slot B, two in 9 and B. When writing, the places that are free ask.
    wire [1:0] free = left < {12'd0, 2'd3 - count} ? left[1:0] : 2'd3 - count;
    always_comb begin
        dma_req = '0;
        if (dma_on && reading) dma_req = {count != 0, count >= 2'd2, count == 2'd3};
        else if (dma_on && writing) dma_req = {free == 2'd3, free >= 2'd2, free != 0};
    end

    // Data separator, after US patent 4,780,844 (Commodore-Amiga, 1988). The
    // angle turns once per bit cell: at the nominal rate of 146 that is 14 steps
    // of the 7 MHz clock, or 28 without FAST. Flux pulses belong in the middle
    // of a turn. A pulse that comes early or late moves the angle by one to
    // four times 112/2048 of a turn, spread over the next steps. If one of the
    // two pulses before it, or both, missed on the same side, the rate changes too.
    // Without pulses it stays what it was.
    localparam logic [7:0] RATE = 8'd146, RATE_MIN = 8'd134, RATE_MAX = 8'd159;
    logic [11:0] angle;                   // eleven bits with FAST
    logic        turned;                  // the last step ended a turn
    logic [7:0]  rate;
    logic [1:0]  was_late;                // the last two pulses
    logic        fix, fix_late;
    logic [1:0]  fix_n;                   // steps to correct in each four, less one
    logic [2:0]  fix_step;
    logic        pulse_q, hit, seen;
    wire         fixing = fix && fix_step[1:0] <= fix_n;
    wire  [12:0] sum = {1'b0, angle[11] && !fast, angle[10:0]} +
                       (!fixing ? {5'd0, rate} : fix_late ? 13'(RATE) - 13'd112 : 13'(RATE) + 13'd112) +
                       (turned ? (fast ? 13'd4 : 13'd8) : 13'd0);
    wire         turn = fast ? sum[11] : sum[12];
    wire  [2:0]  eighth = fast ? angle[10:8] : angle[11:9];
    wire         late   = eighth[2];
    wire  [1:0]  miss   = late ? eighth[1:0] : ~eighth[1:0];
    wire  [1:0]  same   = 2'(was_late[0] == late) + 2'(was_late[1] == late);
    wire  [7:0]  change = same == 2'd0 ? 8'd0 : 8'(miss) + 8'(same) - 8'd1;
    always_ff @(posedge clk)
        if (rst) begin
            angle <= '0; turned <= 1'b0; rate <= RATE; was_late <= 2'b01;
            {fix, fix_late, fix_n, fix_step} <= '0; pulse_q <= 1'b1; {hit, seen} <= '0;
        end else begin
            pulse_q <= rd_pulse_n;
            if (pulse_q && !rd_pulse_n) hit <= 1'b1;
            else if (ce7) hit <= 1'b0;
            if (ce7) begin
                angle <= sum[11:0]; turned <= turn;
                seen  <= !turn && (seen || hit);
                fix_step <= fix_step + 3'd1;
                if (fix_step == (fast ? 3'd3 : 3'd7)) fix <= 1'b0;
                if (writing) begin fix <= 1'b0; rate <= RATE; end
                else if (hit) begin
                    fix <= 1'b1; fix_late <= late; fix_n <= miss; fix_step <= '0;
                    was_late <= {was_late[0], late};
                    if (late) rate <= rate < RATE_MIN + change ? RATE_MIN : rate - change;
                    else      rate <= rate > RATE_MAX - change ? RATE_MAX : rate + change;
                end
            end
        end
    wire bit_tick = ce7 && turn;

    // Words. The bit counter runs all the time, whether a transfer starts or
    // not. Only WORDSYNC sets it, at every match.
    //
    // A read is over when its last word has been taken in and the queue is empty.
    // If the queue is empty at the moment that word is complete, both are true
    // before the word is in the queue: the read ends there and the word is lost.
    wire [15:0] shift_next = {shift[14:0], seen || hit};
    wire sync_hit  = bit_tick && !writing && shift_next == dsksync;
    wire word_tick = bit_tick && bits == 4'd15;
    wire word_in   = left != 0 && (writing ? rga_we && rga_dma && rga == R_DSKDAT :
                                   word_tick && reading && (!wordsync || synced) && count != 2'd3);
    wire word_out  = count != 0 && (writing ? word_tick : dma_take);
    wire word_lost = word_in && reading && left == 14'd1 && count == 0;
    wire push      = word_in && !word_lost;
    logic       gate;
    logic [1:0] wr_line;                  // bits on their way to the pin

    always_ff @(posedge clk) begin
        int_blk <= 1'b0; int_syn <= 1'b0; wr_data <= 1'b0;
        if (rst) begin
            {dsklen, shift, left, count, bits, byte_data, wr_line, dma_word} <= '0; dsksync <= 16'h4489;
            {active, synced, byte_valid, gate} <= '0;
            for (int i = 0; i < 3; i++) queue[i] <= '0;
        end else begin
            if (cck_end && byte_read) byte_valid <= 1'b0;     // a byte that ends right now stays
            if (bit_tick) begin
                bits <= bits + 4'd1;
                shift <= writing ? {shift[14:0], 1'b0} : shift_next;
                if (!writing && bits[2:0] == 3'd7) begin byte_valid <= 1'b1; byte_data <= shift_next[7:0]; end
                if (sync_hit) begin
                    int_syn <= 1'b1;
                    if (wordsync) begin bits <= '0; synced <= 1'b1; end
                end
                // The gate closes when the last word has left the shift
                // register. The last three bits have not reached the pin by
                // then, and the disk never gets them.
                wr_line <= {wr_line[0], gate && shift[15]};
                wr_data <= wr_line[1];
            end
            if (writing && word_out) begin shift <= queue[0]; gate <= 1'b1; end
            if (!writing) begin gate <= 1'b0; wr_line <= '0; end

            if (word_out) begin dma_word <= queue[0]; queue[0] <= queue[1]; queue[1] <= queue[2]; end
            if (push) queue[count - 2'(word_out)] <= writing ? cdb : shift_next;
            count <= count + 2'(push) - 2'(word_out);
            if (word_in) left <= left - 14'd1;
            if (word_lost || (left == 0 && (writing ? word_tick && count == 0 : reading && word_out && count == 2'd1)))
                begin active <= 1'b0; int_blk <= 1'b1; end
            if (rga_we)
                case (rga)
                    R_DSKSYNC: dsksync <= cdb;
                    R_DSKLEN: begin
                        dsklen <= cdb;
                        if (!cdb[15]) active <= 1'b0;
                        else if (dsklen[15]) begin        // the second write in a row starts it
                            // A transfer of no words is over at once.
                            active <= cdb[13:0] != 0; int_blk <= cdb[13:0] == 0;
                            left <= cdb[13:0]; count <= '0; synced <= 1'b0;
                        end
                    end
                    default: ;
                endcase
        end
    end
    assign wr_gate = writing && gate;
    assign dskbytr = {byte_valid, dma_on && dsklen[15], dma_write, shift == dsksync, 4'd0, byte_data};
    wire unused = &{1'b0, adkcon[15:11], adkcon[9], adkcon[7:0]};
endmodule
