// SPDX-License-Identifier: GPL-3.0-or-later
// The AmigaNext's graphics board: 127 MiB of memory, registers from 07FF0000 on, and a blitter that fills and copies
// rectangles of 32-bit pixels. gfx_port.sv brings the processor's accesses, one after the other. A command to the
// blitter is one of them, so whatever the processor does after it sees its result.
//
// The memory is the host's, 1 MiB further on in its window's upper half: the hard disk's page is at the start of that. Someone else shows the picture (amiga_screen.sv); this says where it is and
// whether it may have changed. A pixel's bytes are blue, green, red and one that doesn't count.
//
// Registers, long words:
//   00  read: FE500001
//   04  control: bit 0 shows the board's picture instead of the Amiga's
//   08  the picture's address on the board, 0C its bytes from line to line; both a multiple of 64
//   10  read: bits 31..16 count pictures, bit 1 is set between them, bit 0 while there is something left to do
//   20  source, 24 destination: addresses on the board; 28 and 2C their bytes from line to line, a multiple of 4
//   30  height and width, a word each, up to 8191
//   34  the pixel to fill with
//   38  write 1 to fill, 2 to copy. A copy may overlap itself if both line lengths are the same.
module gfx_board (
    input  logic         clk,
    input  logic         reset_n,          // the memory's side starts anew as well
    input  logic         hold,             // no new accesses; idle says when the last one is over
    input  logic         board_off,        // the Amiga's own reset: the picture goes
    // gfx_port.
    input  logic         e_valid, e_read,
    input  logic [26:4]  e_addr,
    input  logic [15:0]  e_be,
    input  logic [127:0] e_data,
    output logic         e_take,
    output logic         answer,
    output logic [127:0] answer_data,
    output logic         working,
    // The picture.
    output logic         show,
    output logic [26:0]  start,
    output logic [15:0]  stride,
    output logic         changed,          // since seen
    input  logic         seen,
    // Avalon master in lines of 16 bytes. Bursts stay within 1 KiB.
    output logic [26:4]  m_address,
    output logic [6:0]   m_burstcount,
    output logic         m_read, m_write,
    output logic [127:0] m_writedata,
    output logic [15:0]  m_byteenable,
    input  logic         m_waitrequest,
    input  logic [127:0] m_readdata,
    input  logic         m_readdatavalid, m_writeresponsevalid,
    output logic         idle
);
    function automatic logic [31:0] swap(input logic [31:0] v);
        swap = {v[7:0], v[15:8], v[23:16], v[31:24]};
    endfunction
    localparam logic [3:0] MOST_WRITES = 4'd8;
    logic [3:0]  writes;                   // bursts without an answer
    logic        locked;                   // a write is waiting, or its burst isn't over
    wire         may_write = locked || writes != MOST_WRITES;

    // Registers. -------------------------------------------------------------------------------
    logic [26:2] source, target;
    logic [15:2] source_step, target_step;
    logic [12:0] width, height;
    logic [31:0] colour;
    logic        fill, go;
    wire         registers = &e_addr[26:20];
    wire         blitting;
    logic        quiet;                    // held, and no command is waiting to be taken
    wire         mine = e_valid && !blitting && !go && !quiet;     // a single access
    wire         one_write = mine && !e_read && !registers;
    logic        reading;
    wire         one_read = mine && e_read && writes == 0 && !reading;
    wire         set = mine && !e_read && registers;
    always_ff @(posedge clk or negedge reset_n)
        if (!reset_n) begin
            {show, start, stride, go, fill, changed} <= '0;
        end else begin
            go <= 1'b0;
            if (seen) changed <= 1'b0;
            // What is written now may arrive after the picture was looked at.
            if (set || writes != 0 || blitting) changed <= 1'b1;
            if (set)
                for (int i = 0; i < 4; i++)
                    if (&e_be[4*i +: 4])
                        case ({e_addr[7:4], 2'(i)})
                            6'h01: show <= e_data[32*i + 24];
                            6'h02: start <= 27'(swap(e_data[32*i +: 32])) & ~27'h3F;
                            6'h03: stride <= 16'(swap(e_data[32*i +: 32])) & ~16'h3F;
                            6'h08: source <= 25'(swap(e_data[32*i +: 32]) >> 2);
                            6'h09: target <= 25'(swap(e_data[32*i +: 32]) >> 2);
                            6'h0A: source_step <= 14'(swap(e_data[32*i +: 32]) >> 2);
                            6'h0B: target_step <= 14'(swap(e_data[32*i +: 32]) >> 2);
                            6'h0C: {height, width} <= {13'(swap(e_data[32*i +: 32]) >> 16), 13'(swap(e_data[32*i +: 32]))};
                            6'h0D: colour <= e_data[32*i +: 32];
                            6'h0E: begin
                                fill <= e_data[32*i + 24]; go <= (e_data[32*i + 24] || e_data[32*i + 25]) && width != 0 && height != 0;
                            end
                            default: ;
                        endcase
            if (board_off) show <= 1'b0;
        end

    // The blitter goes through the rows, and through each in blocks of 64 lines of the target. It has two buffers: one
    // fills with the next block while the other is written. ---------------------------------------
    typedef enum logic [3:0] {OFF, FIRST, FIRST2, ROW, ROW2, BLOCK, ASK, NEXT, FINISH} state_t;
    state_t       state;
    logic         backward;                // from the end, as the target lies behind the source
    logic [26:2]  s, d, d_last;            // this row's pixels
    logic [26:2]  s_skip, d_skip;
    logic [12:0]  rows;
    logic [26:2]  delta;
    logic [26:10] block;
    logic         put, get, take;          // buffers
    logic [1:0]   used, ready;
    logic [26:4]  to [2];
    logic [6:0]   count [2], need [2];
    logic [3:0]   first_px [2], last_px [2];
    logic [1:0]   turn [2];
    logic [6:0]   got;
    logic [26:4]  ask_at;
    logic [6:0]   ask_left;
    wire  [26:4]  d0 = d[26:4], d1 = d_last[26:4];
    wire          at_first = block == d0[26:10], at_last = block == d1[26:10];
    wire  [26:4]  lo = at_first ? d0 : {block, 6'd0};
    wire  [26:4]  hi = at_last ? d1 : {block, 6'd63};
    wire  [6:0]   lines = 7'(hi - lo) + 7'd1;
    wire          row_ends = backward ? at_first : at_last;
    wire  [6:0]   room = 7'd64 - {1'b0, ask_at[9:4]};
    wire  [6:0]   ask_count = ask_left < room ? ask_left : room;
    wire          ask = state == ASK && !locked;
    wire          asked = ask && !m_waitrequest;
    assign blitting = state != OFF;
    assign working = blitting || go || reading || writes != 0;

    // The buffers.
    (* ramstyle = "M20K, no_rw_check" *) logic [127:0] buffer [256];
    logic [127:0] q, earlier;
    logic [6:0]   at, left;                // the writer's place
    logic         fetch;
    typedef enum logic [1:0] {W_IDLE, W_FETCH, W_FETCH2, W_BURST} writer_t;
    writer_t      writer;
    wire          sending = writer == W_BURST && may_write;
    wire          sent = sending && !m_waitrequest && !(ask && !locked);
    assign fetch = writer != W_BURST || sent;
    always_ff @(posedge clk) begin
        if (m_readdatavalid && !reading) buffer[{get, got}] <= m_readdata;
        if (fetch) q <= buffer[{take, at}];
        if (fetch) earlier <= q;
    end
    wire [255:0] both = {q, earlier};
    wire [127:0] moved = 128'(both >> {turn[take], 5'd0});
    wire [6:0]   n = count[take];
    logic [15:0] be;
    always_comb
        for (int i = 0; i < 4; i++)
            be[4*i +: 4] = {4{(left != n || first_px[take][i]) && (left != 7'd1 || last_px[take][i])}};

    assign m_read       = ask || (one_read && !locked);
    assign m_write      = !m_read && (sending || (one_write && may_write));
    logic [26:4] place;
    assign place        = ask ? ask_at : writer == W_BURST ? to[take] : e_addr;
    assign m_address    = {place[26:20] + 7'd1, place[19:4]};
    assign m_burstcount = ask ? ask_count : writer == W_BURST ? n : 7'd1;
    assign m_writedata  = writer == W_BURST ? (fill ? {4{colour}} : moved) : e_data;
    assign m_byteenable = m_read ? '1 : &place[26:20] ? '0 : writer == W_BURST ? be : e_be;     // nothing goes to the disk's MiB
    wire   write_ends   = m_write && !m_waitrequest && (writer != W_BURST || left == 7'd1);
    assign e_take       = set || (one_write && m_write && !m_waitrequest) || (reading && m_readdatavalid);
    assign idle         = !blitting && !go && !reading && writes == 0 && !locked;

    always_ff @(posedge clk or negedge reset_n)
        if (!reset_n) begin
            state <= OFF; writer <= W_IDLE; {writes, locked, used, ready, put, get, take, got, reading, answer} <= '0; quiet <= 1'b1;
        end else begin
            writes <= writes + 4'(write_ends) - 4'(m_writeresponsevalid);
            locked <= m_write && !write_ends;
            quiet <= hold && !((m_read && m_waitrequest) || (m_write && !write_ends));

            // A single read.
            if (one_read && m_read && !m_waitrequest) reading <= 1'b1;
            if (reading && m_readdatavalid) begin reading <= 1'b0; answer_data <= m_readdata; answer <= !answer; end

            case (state)
                OFF: if (go) begin state <= FIRST; backward <= !fill && target > source; rows <= height; end
                FIRST: begin
                    s_skip <= 25'(source_step) * (25'(height) - 25'd1); d_skip <= 25'(target_step) * (25'(height) - 25'd1); state <= FIRST2;
                end
                FIRST2: if (writes == 0) begin             // what the processor wrote is there
                    s <= source + (backward ? s_skip : '0); d <= target + (backward ? d_skip : '0); state <= ROW;
                end
                ROW: begin d_last <= d + 25'(width) - 25'd1; delta <= s - d; state <= ROW2; end
                ROW2: begin block <= backward ? d1[26:10] : d0[26:10]; state <= BLOCK; end
                BLOCK:
                    if (quiet) state <= FINISH;
                    else if (!used[put]) begin
                        used[put] <= 1'b1; ready[put] <= fill; to[put] <= lo; count[put] <= lines;
                        first_px[put] <= at_first ? 4'hF << d[3:2] : '1; last_px[put] <= at_last ? 4'hF >> (2'd3 - d_last[3:2]) : '1;
                        turn[put] <= delta[3:2]; need[put] <= lines + 7'(delta[3:2] != 0);
                        ask_at <= lo + delta[26:4]; ask_left <= lines + 7'(delta[3:2] != 0);
                        put <= !put;
                        if (!fill) state <= ASK;
                        else begin block <= block + 17'd1; if (row_ends) state <= NEXT; end
                    end
                ASK: if (asked) begin
                    ask_at <= ask_at + 23'(ask_count); ask_left <= ask_left - ask_count;
                    if (ask_left == ask_count) begin block <= backward ? block - 17'd1 : block + 17'd1; state <= row_ends ? NEXT : BLOCK; end
                end
                NEXT: begin
                    rows <= rows - 13'd1; state <= rows == 13'd1 ? FINISH : ROW;
                    s <= backward ? s - 25'(source_step) : s + 25'(source_step);
                    d <= backward ? d - 25'(target_step) : d + 25'(target_step);
                end
                default: if (used == 0 && writes == 0 && writer == W_IDLE) state <= OFF;       // FINISH
            endcase

            // What was read fills the buffers in turn.
            if (m_readdatavalid && !reading) begin
                got <= got + 7'd1;
                if (got + 7'd1 == need[get]) begin got <= '0; ready[get] <= 1'b1; get <= !get; end
            end else if (fill && state == OFF) get <= put;

            case (writer)
                W_IDLE: if (used[take] && ready[take]) begin writer <= W_FETCH; left <= n; end
                W_FETCH: writer <= W_FETCH2;
                W_FETCH2: writer <= W_BURST;
                W_BURST: if (sent) begin
                    left <= left - 7'd1;
                    if (left == 7'd1) begin writer <= W_IDLE; used[take] <= 1'b0; ready[take] <= 1'b0; take <= !take; end
                end
            endcase
            at <= writer == W_IDLE ? 7'd0 : fetch ? at + 7'd1 : at;
        end
endmodule
