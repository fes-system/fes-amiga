// SPDX-License-Identifier: GPL-3.0-or-later
// The processor's side of the AmigaNext's graphics board (gfx_board.sv): single operands on the fast processor's
// clock in, lines of 16 bytes on the machine's clock out, strictly in order.
//
// Writes are posted. Those to one line are put together until the processor writes elsewhere, reads, or pauses. A line
// that was read is kept until the next write; nothing but a write changes the memory, as the blitter's commands are
// writes too.
//
// The bytes of a line are in the order of their addresses: address 0 is in bits 7 to 0.
module gfx_port (
    input  logic         clk, fast_clk,    // they rise together
    input  logic         rst,              // on fast_clk; lasts several clocks of clk
    input  logic         req, we,          // held until ack
    input  logic [26:0]  addr,
    input  logic [1:0]   size,             // 1, 2 or 4 bytes
    input  logic [31:0]  wdata,
    output logic         ack,
    output logic [31:0]  rdata,
    // The board, on clk.
    output logic         e_valid, e_read,
    output logic [26:4]  e_addr,
    output logic [15:0]  e_be,
    output logic [127:0] e_data,
    input  logic         e_take,
    input  logic         answer,           // toggles when answer_data is new
    input  logic [127:0] answer_data,
    input  logic [31:1]  status,
    input  logic         working
);
    localparam logic [31:0] IDENTITY = 32'hFE50_0001;
    localparam logic [6:0]  REGISTERS = 7'h7F;                 // the last MiB
    function automatic logic [31:0] swap(input logic [31:0] v);
        swap = {v[7:0], v[15:8], v[23:16], v[31:24]};
    endfunction

    // The queue between the clocks. ------------------------------------------------------------
    (* ramstyle = "MLAB, no_rw_check" *) logic [167:0] queue [16];
    logic [4:0]   head = '0, head_there = '0, tail = '0, tail_here = '0;     // head on fast_clk, tail on clk
    logic         push;
    logic [167:0] pushed;
    logic [4:0]   used;
    assign used = head - tail_here;
    wire full = used[4];
    always_ff @(posedge fast_clk) begin
        tail_here <= tail;
        if (push) begin queue[head[3:0]] <= pushed; head <= head + 5'd1; end
        if (rst) head <= '0;
    end
    logic rst_there = 1'b1;                                    // head is 0 all the while, so head_there needs no reset
    wire  load = tail != head_there && (!e_valid || e_take);
    always_ff @(posedge clk) begin
        rst_there <= rst; head_there <= head;
        if (e_take) e_valid <= 1'b0;
        if (load) begin {e_read, e_addr, e_be, e_data} <= queue[tail[3:0]]; e_valid <= 1'b1; tail <= tail + 5'd1; end
        if (rst_there) begin tail <= '0; e_valid <= 1'b0; end
    end

    // The operand. -----------------------------------------------------------------------------
    typedef enum logic [3:0] {IDLE, PLACE, MERGE, MERGE2, LOOK, TAKE, ASK, WAIT, REPLY} state_t;
    state_t       state = IDLE;
    logic [26:0]  a;
    logic [1:0]   n;
    logic         w, registers, second;    // the second line of an operand that lies in two
    logic [31:0]  v;                       // its bytes, the first in bits 7 to 0
    logic [31:0]  turned;                  // those bytes where they belong in a long word, the same in all of them
    logic [6:0]   turned_be;               // which they are, from the long word on that the first is in
    logic         held = 1'b0, held_regs;  // the line that is being put together
    logic [26:4]  held_line;
    logic [15:0]  held_be;
    logic [127:0] held_data;
    logic         kept = 1'b0;             // the line that was read
    logic [26:4]  kept_line;
    logic [127:0] kept_data;
    logic         answer_here = 1'b0, answer_seen = 1'b0, status_read, busy;
    logic [31:0]  status_here;
    logic [4:0]   pause;
    logic [26:4]  line;
    logic         fits, hit;               // it goes into the line that is held; the line is kept
    logic [31:0]  part;
    wire          crosses = {1'b0, a[3:0]} + (5'd1 << n) > 5'd16;
    wire  [19:0]  wide_be = 20'(turned_be) << {a[3:2], 2'b00};
    wire  [15:0]  new_be = second ? 16'(wide_be[19:16]) : wide_be[15:0];
    wire  [127:0] new_data = {4{turned}};
    wire          flush = held && !full && (state == ASK || (state == REPLY && registers) || (state == IDLE && (held_regs || pause == '1)) ||
                                            ((state == MERGE || state == MERGE2) && !fits));
    wire          ask = state == ASK && !held && !full;
    assign push = flush || ask;
    assign pushed = ask ? {1'b1, line, 144'd0} : {1'b0, held_line, held_be, held_data};
    always_ff @(posedge fast_clk) begin
        ack <= 1'b0; answer_here <= answer;
        status_here <= {status, 1'b0}; busy <= working || e_valid || used != 0 || head != head_there;
        pause <= state == IDLE && held ? pause + 5'(pause != '1) : '0;
        if (flush) held <= 1'b0;
        case (state)
            IDLE: if (req && !ack) begin
                {a, n, w} <= {addr, size, we}; second <= 1'b0; registers <= addr[26:20] == REGISTERS;
                v <= swap(size == 2'd0 ? {wdata[7:0], 24'd0} : size == 2'd1 ? {wdata[15:0], 16'd0} : wdata);
                state <= PLACE;
                if (we) begin ack <= 1'b1; kept <= 1'b0; end
            end
            PLACE: begin
                for (int i = 0; i < 4; i++) turned[8*i +: 8] <= v[{2'(i) - a[1:0], 3'd0} +: 8];
                turned_be <= (n == 2'd0 ? 7'h1 : n == 2'd1 ? 7'h3 : 7'hF) << a[1:0];
                line <= a[26:4]; fits <= held && !held_regs && !registers && held_line == a[26:4];
                status_read <= a[15:2] == 14'h4;
                state <= w ? MERGE : registers ? REPLY : LOOK;
            end
            MERGE, MERGE2: if (!held || fits) begin
                held <= 1'b1; held_line <= line; held_regs <= registers; held_be <= (fits ? held_be : '0) | new_be;
                for (int i = 0; i < 16; i++) if (new_be[i]) held_data[8*i +: 8] <= new_data[8*i +: 8];
                second <= 1'b1; line <= line + 23'd1; fits <= 1'b0; state <= state == MERGE && crosses ? MERGE2 : IDLE;
            end
            LOOK: begin
                hit <= kept && kept_line == line; state <= TAKE;
                part <= second ? kept_data[31:0] << {4'd0 - a[3:0], 3'd0} : 32'(kept_data >> {a[3:0], 3'd0});
            end
            TAKE:
                if (!hit) state <= ASK;
                else begin
                    v <= second ? v | part : part;
                    second <= 1'b1; line <= line + 23'd1; state <= !second && crosses ? LOOK : REPLY;
                end
            ASK: if (ask) begin state <= WAIT; kept <= 1'b0; end
            WAIT: if (answer_here != answer_seen) begin
                answer_seen <= answer_here; kept <= 1'b1; kept_line <= line; kept_data <= answer_data; state <= LOOK;
            end
            // REPLY. Writes set out before a register is read, so that someone who waits for them gets them.
            default: if (!(registers && held)) begin
                ack <= 1'b1; state <= IDLE;
                rdata <= registers ? (status_read ? {status_here[31:1], busy || used != 0} : IDENTITY)          // long words only
                                   : swap(v) >> (n == 2'd0 ? 24 : n == 2'd1 ? 16 : 0);
            end
        endcase
        if (rst) begin                                         // the board starts anew as well
            state <= IDLE; held <= 1'b0; kept <= 1'b0; ack <= 1'b0; answer_seen <= answer_here;
        end
    end
endmodule
