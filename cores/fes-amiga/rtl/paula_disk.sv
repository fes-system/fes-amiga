// SPDX-License-Identifier: GPL-3.0-or-later
// Paula's disk controller: data separator, sync detector, three-word FIFO and
// serial write output.
module paula_disk
    import amiga_pkg::*;
(
    input  logic        clk, rst,
    input  logic        cck_end,
    input  rga_t        rga,
    input  logic        rga_we, rga_dma,
    input  logic        byte_read,        // DSKBYTR read this slot
    input  logic [15:0] cdb,
    input  logic        dma_on,           // DMAEN and DSKEN
    input  logic [15:0] adkcon,
    input  logic        dma_latch,        // Agnus sampled dma_req
    input  logic        dma_pop,          // a disk slot stores dma_word (held to cck_end)
    output logic [2:0]  dma_req,
    output logic        dma_write,        // RAM to disk
    output logic [15:0] dma_word,
    output logic [15:0] dskbytr,
    output logic        int_blk, int_syn,
    input  logic        rd_pulse_n,       // flux transitions from the drive
    output logic        wr_data, wr_gate
);
    logic [15:0] dsklen, dsksync, shift;
    logic        armed, active, synced;
    logic [13:0] left;
    logic [15:0] fifo [3];
    logic [1:0]  count;
    logic [3:0]  bits;
    logic [2:0]  bbits;
    logic        byte_valid;
    logic [7:0]  byte_data;
    wire fast = adkcon[8], wordsync = adkcon[10];

    assign dma_write = dsklen[14];
    wire reading = active && !dma_write;
    wire writing = active && dma_write;
    assign dma_word  = fifo[0];

    // One request per word waiting (reads) or per free word (writes).
    logic [1:0] want;
    always_comb begin
        want = '0;
        if (dma_on && active && left != 0) begin
            want = dma_write ? 2'd3 - count : count;
            if (left < {12'd0, want}) want = left[1:0];
        end
    end
    assign dma_req = {want == 2'd3, want >= 2'd2, want != 2'd0};

    // Bit cells last seven colour clocks (56 of the 28 MHz clock) with FAST and
    // fourteen without. The data separator nudges its cell counter so that flux
    // pulses fall in the middle of a cell.
    logic [6:0] cell_cnt;
    logic       pulse_q, seen;
    wire  [6:0] cell_last = fast ? 7'd55 : 7'd111;
    wire  [6:0] cell_mid  = fast ? 7'd28 : 7'd56;
    wire  pulse    = pulse_q && !rd_pulse_n;
    wire  bit_tick = cell_cnt >= cell_last;
    wire  rx_bit   = seen | pulse;
    wire [15:0] shift_next = {shift[14:0], rx_bit};
    wire sync_hit = bit_tick && !writing && shift_next == dsksync;

    wire push_rd = bit_tick && reading && (!wordsync || synced) && bits == 4'd15 && count != 2'd3;
    wire push_wr = rga_we && rga == R_DSKDAT && (rga_dma || !active);
    wire take_wr = bit_tick && writing && bits == 4'd15 && count != 0;
    wire pop     = (dma_pop && cck_end) || take_wr;
    wire push    = push_rd || push_wr;
    wire dma_word_done = cck_end && dma_on && ((dma_pop && reading) || (push_wr && writing));

    always_ff @(posedge clk) begin
        int_blk <= 1'b0; int_syn <= 1'b0;
        if (rst) begin
            {dsklen, dsksync, shift} <= '0; dsksync <= 16'h4489;
            {armed, active, synced, byte_valid, seen, wr_data} <= '0; pulse_q <= 1'b1;
            left <= '0; count <= '0; bits <= '0; bbits <= '0; byte_data <= '0; cell_cnt <= '0;
            for (int i = 0; i < 3; i++) fifo[i] <= '0;
        end else begin
            pulse_q <= rd_pulse_n;
            wr_data <= 1'b0;
            cell_cnt <= bit_tick ? 7'd0 : cell_cnt + 7'd1;
            if (pulse && !writing && !bit_tick) begin
                // A quarter of the phase error is corrected on each pulse.
                if (cell_cnt < cell_mid) cell_cnt <= cell_cnt + 7'd1 + ((cell_mid - cell_cnt) >> 2);
                else                     cell_cnt <= cell_cnt + 7'd1 - ((cell_cnt - cell_mid) >> 2);
            end
            seen <= bit_tick ? 1'b0 : seen | pulse;

            if (bit_tick) begin
                bits <= bits + 4'd1; bbits <= bbits + 3'd1;
                if (!writing) begin
                    shift <= shift_next;
                    if (bbits == 3'd7) begin byte_valid <= 1'b1; byte_data <= shift_next[7:0]; end
                    if (sync_hit) begin
                        int_syn <= 1'b1;
                        if (wordsync) begin bits <= '0; bbits <= '0; synced <= 1'b1; end
                    end
                end else begin
                    shift <= {shift[14:0], 1'b0};
                    wr_data <= shift[15];
                    if (bits == 4'd15) begin
                        shift <= count != 0 ? fifo[0] : 16'd0;
                        // The gate closes once the last word has left.
                        if (left == 0 && count == 0) begin active <= 1'b0; int_blk <= 1'b1; end
                    end
                end
            end

            if (pop) begin fifo[0] <= fifo[1]; fifo[1] <= fifo[2]; end
            if (push) fifo[count - 2'(pop)] <= push_wr ? cdb : shift_next;
            count <= count + 2'(push) - 2'(pop);
            if (pop && count == 0) count <= 2'(push);

            if (dma_word_done && left != 0) begin
                left <= left - 14'd1;
                if (left == 14'd1 && reading) begin active <= 1'b0; int_blk <= 1'b1; end
            end
            if (cck_end && byte_read) byte_valid <= 1'b0;
            if (rga_we)
                case (rga)
                    R_DSKSYNC: dsksync <= cdb;
                    R_DSKLEN: begin
                        dsklen <= cdb; armed <= cdb[15];
                        if (!cdb[15]) active <= 1'b0;
                        else if (armed && dsklen[15]) begin
                            // A transfer of no words is over at once.
                            active <= cdb[13:0] != 0; int_blk <= cdb[13:0] == 0;
                            left <= cdb[13:0]; count <= '0; synced <= 1'b0; bits <= '0;
                        end
                    end
                    default: ;
                endcase
        end
    end
    assign wr_gate = writing;
    assign dskbytr = {byte_valid, dma_on && active, dma_write, shift == dsksync, 4'd0, byte_data};
    wire unused = &{1'b0, dma_latch, adkcon[15:11], adkcon[9], adkcon[7:0]};
endmodule
