// SPDX-License-Identifier: GPL-3.0-or-later
// The sound part of the AmigaNext's board: one stereo stream of 16 bits at 48 kHz, beside Paula.
//
// The processor writes pairs of samples into a queue of 2048, which lasts 43 ms, and an interrupt asks for more. The
// queue is here and not in the board's memory, because the processor can't get there while the blitter works, which is
// up to 10 ms. These registers have a way of their own, past gfx_port's queue, for the same reason.
//
// Registers, long words:
//   00  read: FE500101
//   04  control: bit 0 plays, bit 1 allows the interrupt, a 1 to bit 2 empties the queue
//   08  the interrupt comes while this many pairs or fewer are in the queue
//   0C  read: bits 11..0 are the pairs in the queue, bit 30 the interrupt, and bit 31 says that the queue ran
//       out while it played, since it was emptied
//   10  write a pair, left in the high word. It is lost if the queue is full.
module board_sound (
    input  logic         clk, fast_clk,    // they rise together
    input  logic         fast_rst,         // both on clk. fast_rst is the card's, and lasts
    input  logic         rst,              // the Amiga's own reset: silence
    input  logic         req, we,          // on fast_clk, held until ack
    input  logic [4:2]   addr,
    input  logic [31:0]  wdata,
    output logic         ack,
    output logic [31:0]  rdata,
    output logic         int_n,
    output logic signed [15:0] left, right
);
    localparam logic [31:0] IDENTITY = 32'hFE50_0101;
    localparam int DEPTH = 2048;
    // The rate is the HDMI transmitter's own. The PLL divides by 126 for clk and by 291 for the sound's clock, which is 256
    // times the rate (model_clocks.py). So HDMI takes every pair once; an exact 48 kHz would lose eleven of them a second.
    localparam logic [13:0] RATE_UP = 14'd21, RATE_DOWN = 14'd12416;       // 126 / (291 * 256)

    // One access at a time: a toggle there and one back. ----------------------------------------
    logic go = 1'b0, seen = 1'b0, back = 1'b0, busy = 1'b0;
    always_ff @(posedge fast_clk) begin
        ack <= 1'b0; back <= seen;
        if (!busy) begin
            if (req && !ack) begin busy <= 1'b1; go <= !go; end
        end else if (back == go) begin busy <= 1'b0; ack <= 1'b1; end
        if (fast_rst) begin busy <= 1'b0; ack <= 1'b0; go <= back; end
    end
    wire access = go != seen;

    // The queue. ---------------------------------------------------------------------------------
    (* ramstyle = "M20K, no_rw_check" *) logic [31:0] queue [DEPTH];
    logic [10:0] head, tail;
    logic [11:0] count, limit;
    logic        play, allowed, ran_out, played, some;   // some: there is a pair, and q has had time for it
    logic [13:0] phase;
    logic [31:0] q;
    wire [14:0]  next_phase = {1'b0, phase} + {1'b0, RATE_UP};
    wire         tick = next_phase >= {1'b0, RATE_DOWN};
    wire         push = access && we && addr == 3'd4 && !count[11];
    wire         pull = tick && play && some;
    always_ff @(posedge clk) begin
        if (push) queue[head] <= wdata;
        q <= queue[tail];
    end
    always_ff @(posedge clk) begin
        seen <= go;
        phase <= 14'(tick ? next_phase - {1'b0, RATE_DOWN} : next_phase);
        count <= count + 12'(push) - 12'(pull);
        if (push) head <= head + 11'd1;
        if (pull) tail <= tail + 11'd1;
        some <= count != 0;
        if (tick) begin
            {left, right} <= pull ? q : '0;
            played <= play && (played || some);
            if (play && played && !some) ran_out <= 1'b1;
        end
        int_n <= !(allowed && count <= limit);
        if (access) begin
            rdata <= addr == 3'd3 ? {ran_out, !int_n, 18'd0, count} : IDENTITY;
            if (we)
                case (addr)
                    3'd1: begin
                        {allowed, play} <= wdata[1:0];
                        if (wdata[2]) begin {head, tail, count} <= '0; {ran_out, played, some} <= '0; end
                    end
                    3'd2: limit <= wdata[11:0];
                    default: ;
                endcase
        end
        if (rst) begin {play, allowed, ran_out, played, some, head, tail, count, limit, phase} <= '0; {left, right} <= '0; int_n <= 1'b1; end
    end
    wire unused = &{1'b0, wdata[31:12]};
endmodule
