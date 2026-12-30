// SPDX-License-Identifier: GPL-3.0-or-later
// The A4000's processor card with FES's fast 680x0 (fast68k), a second-level cache of 128 KiB, and the fast RAM's side
// of the main board. The board (a1200_machine.sv) sees a 68EC020's bus cycles, as from a1230_card.sv, and the
// addresses are that card's:
//   07000000-07FFFFFF  16 MiB on the main board
//   FF000000-FF00FFFF  the configuration of a Zorro III board until it has an address
//   a 64 MiB block     that board's 48 MiB from its start on; the last quarter is empty
//   a 128 MiB block    with GFX, the graphics board, which is configured after that one
//   everything else    the board, whose Fat Gary ends the cycle
//
// fast_clk is six times clk and they rise together, so nothing here crosses between clocks that are strangers. What goes
// from one to the other leaves a register and ends in one; a toggle says that it is new.
//
// Fast RAM and the Kickstart are cached, in the processor and here, and nothing else is: the chips write to chip RAM
// behind the processor's back. Instructions from there are read line by line and used once.
//
// The second-level cache is direct mapped, with lines of 32 bytes. It writes back, so memory is not up to date.
// A reset of the processor leaves it alone. When the machine starts anew the Kickstart may be another one, so its lines go.
module fast_card #(
    parameter bit EXT_ROM = 1'b0,         // the machine has a second ROM of 512 KiB at E00000: cached like the Kickstart
    parameter bit GFX = 1'b0              // the graphics board has the port of its name (gfx_port.sv)
) (
    input  logic         clk, fast_clk,
    input  logic         rst,              // on clk
    input  logic         memory_ready,     // the fast RAM works and is cleared; the cache is empty before that
    input  logic         phase0,           // changes with every clk; the board's processor clock falls when it is 0

    // The board's processor bus, on clk.
    input  logic         board_reset_in_n,
    output logic         board_reset_out,
    output logic [23:0]  board_addr,
    output logic         board_beyond,     // A31 to A24 are not all 0
    output logic         board_as_n, board_rw,
    output logic [2:0]   board_fc,
    output logic [1:0]   board_siz,
    output logic [31:0]  board_dout,
    input  logic [31:0]  board_din,
    input  logic [1:0]   board_dsack_n,
    input  logic         board_berr_n,
    input  logic [2:0]   board_ipl_n,

    // Fast RAM: lines. One thing at a time; everything keeps its value until the answer.
    output logic         mem_read, mem_write,      // toggle
    output logic [25:5]  mem_addr,
    output logic [1:0]   mem_first,                // the eight bytes that come first; the others follow, wrapping
    output logic [255:0] mem_wdata,
    input  logic [3:0]   mem_got,                  // [n] toggles when the nth eight bytes are in mem_rdata[n]
    input  logic [63:0]  mem_rdata [4],
    input  logic         mem_wrote,                // toggles
    // The graphics board: single operands, on fast_clk. The request stays until the answer.
    output logic         gfx_req, gfx_we,
    output logic [26:0]  gfx_addr,
    output logic [1:0]   gfx_size,
    output logic [31:0]  gfx_wdata,
    input  logic         gfx_ack,
    input  logic [31:0]  gfx_rdata,
    output logic         halted
);
    // Nobody has this number. It is not 2011, which is reserved for boards that aren't sold: UAE's boards have it, so
    // WHDLoad takes a machine with such a board for UAE and looks for UAE's debugger at 00A10000, a bus error here.
    localparam logic [15:0] MANUFACTURER = 16'hFE50;
    localparam logic [7:0]  PRODUCT = 8'd81, GFX_PRODUCT = 8'd82;

    // The processor. -------------------------------------------------------------------------
    logic        cpu_rst = 1'b1, i_req, i_ack, i_nc, i_valid, d_req, d_we, d_ack, d_valid, u_req, u_we, u_ack, u_err, look_nc, reset_out;
    logic [31:5] i_addr;
    logic [31:3] d_addr;
    logic [63:0] line_out;
    logic [255:0] d_wdata;
    logic [31:0] u_addr, u_wdata, u_rdata;
    logic [1:0]  u_size;
    logic [31:12] look;
    logic [2:0]  ipl;
    fast68k cpu (.clk(fast_clk), .rst(cpu_rst), .i_req, .i_addr, .i_ack, .i_nc, .i_valid, .i_data(line_out),
        .d_req, .d_we, .d_addr, .d_wdata, .d_ack, .d_valid, .d_data(line_out),
        .u_req, .u_we, .u_addr, .u_size, .u_wdata, .u_ack, .u_err, .u_rdata, .look, .look_nc, .ipl, .reset_out, .halted, .retired(), .events());

    // Which memory an address belongs to. ------------------------------------------------------
    logic       done, on;                 // the Zorro board has its address, or was told to be quiet
    logic [5:0] base;                     // A31..A26
    logic       gfx_done, gfx_on;         // the same for the graphics board
    logic [4:0] gfx_base;                 // A31..A27
    function automatic logic in_fast(input logic [31:19] a, input logic there, input logic [5:0] start);
        in_fast = a[31:24] == 8'h07 || (there && a[31:26] == start && a[25:24] != 2'b11);
    endfunction
    function automatic logic in_rom(input logic [31:19] a);
        in_rom = a == 13'b0_0000_0001_1111 || (EXT_ROM && a == 13'b0_0000_0001_1100);
    endfunction
    assign look_nc = !in_fast(look[31:19], on, base) && !in_rom(look[31:19]);
    assign i_nc    = !in_fast(i_addr[31:19], on, base) && !in_rom(i_addr[31:19]);

    // Resets. A line that is on its way comes to its end before the processor starts again.
    logic idle, u_idle, cold = 1'b1, warm = 1'b1, board_reset = 1'b1;
    always_ff @(posedge fast_clk) begin
        cold <= !memory_ready; warm <= rst; board_reset <= rst || !board_reset_in_n || !memory_ready;
        cpu_rst <= board_reset || (cpu_rst && !(idle && u_idle));
    end
    always_ff @(posedge clk) board_reset_out <= reset_out;

    // The board's bus, on clk: single operands of any size at any address, with the 68020's
    // dynamic bus sizing, or a line as eight long words. ------------------------------------------
    logic        one_go = 1'b0, line_go = 1'b0;          // toggles of the two that ask, on fast_clk
    logic        one_we;
    logic [31:0] one_addr, one_wdata, board_line_addr;
    logic [1:0]  one_size;
    logic        one_seen = 1'b0, line_seen = 1'b0, one_done = 1'b0, line_got = 1'b0, line_end = 1'b0, one_err;
    logic [31:0] one_rdata;
    logic [63:0] line_rdata;
    typedef enum logic [1:0] {B_IDLE, B_START, B_WAIT, B_DATA} bus_t;
    bus_t        bus = B_IDLE;
    logic        for_line;
    logic [2:0]  left, longs;             // bytes of this operand, long words of this line still to come after this one
    logic [31:0] at, w;
    logic [1:0]  port_n;
    logic        failed;
    wire  [2:0]  room = port_n == 2'b00 ? 3'd4 - {1'b0, at[1:0]} : port_n == 2'b01 ? 3'd2 - {2'b00, at[0]} : 3'd1;
    wire  [2:0]  moved = left < room ? left : room;
    // The bytes of this cycle, at the left end.
    wire  [31:0] seen = board_din << {port_n == 2'b00 ? at[1:0] : port_n == 2'b01 ? {1'b0, at[0]} : 2'b00, 3'b000};
    logic [31:0] joined;
    always_comb
        case (moved)
            3'd1:    joined = {w[23:0], seen[31:24]};
            3'd2:    joined = {w[15:0], seen[31:16]};
            3'd3:    joined = {w[7:0], seen[31:8]};
            default: joined = seen;
        endcase
    wire [31:0] out = board_rw ? '0 : w;                  // the bytes still to be written, at the left end
    always_ff @(posedge clk) begin
        case (bus)
            B_IDLE: begin
                if (one_go != one_seen) begin
                    one_seen <= one_go; for_line <= 1'b0; bus <= B_START;
                    at <= one_addr; left <= 3'd1 << one_size; board_rw <= !one_we;
                    w <= !one_we ? '0 : one_size == 2'd0 ? {one_wdata[7:0], 24'd0} : one_size == 2'd1 ? {one_wdata[15:0], 16'd0} : one_wdata;
                end else if (line_go != line_seen) begin
                    line_seen <= line_go; for_line <= 1'b1; bus <= B_START;
                    at <= board_line_addr; left <= 3'd4; longs <= 3'd7; board_rw <= 1'b1;
                end
            end
            B_START: if (!phase0) begin
                bus <= B_WAIT; board_as_n <= 1'b0;
                board_addr <= at[23:0]; board_beyond <= at[31:24] != 8'd0; board_siz <= left[1:0];
                case (at[1:0])                             // as a 68020 repeats the bytes on its data lines
                    2'd0: board_dout <= out;
                    2'd1: board_dout <= {out[31:24], out[31:8]};
                    2'd2: board_dout <= {2{out[31:16]}};
                    2'd3: board_dout <= {out[31:24], out[31:16], out[31:24]};
                endcase
            end
            B_WAIT: if (!phase0 && (board_dsack_n != 2'b11 || !board_berr_n)) begin
                bus <= B_DATA; port_n <= board_dsack_n; failed <= !board_berr_n;
            end
            B_DATA: if (!phase0) begin
                board_as_n <= 1'b1; at <= at + 32'(moved); left <= left - moved; bus <= B_START;
                w <= board_rw ? joined : w << {moved, 3'b000};
                if (failed || left == moved) begin
                    if (!for_line) begin bus <= B_IDLE; one_done <= one_go; one_rdata <= joined; one_err <= failed; end
                    else begin
                        line_rdata <= {line_rdata[31:0], failed ? '1 : joined};
                        if (!longs[0]) line_got <= !line_got;
                        // The next eight bytes wrap around in the line.
                        if (!longs[0]) at[4:3] <= at[4:3] + 2'd1;
                        at[2] <= longs[0]; at[1:0] <= 2'b00; at[31:5] <= at[31:5];
                        if (longs[0]) at[4:3] <= at[4:3];
                        longs <= longs - 3'd1; left <= 3'd4;
                        if (longs == 3'd0 || failed) begin bus <= B_IDLE; line_end <= line_go; end
                    end
                end
            end
        endcase
        if (rst || !board_reset_in_n) begin                // what was under way ends here
            bus <= B_IDLE; board_as_n <= 1'b1; board_beyond <= 1'b0; one_err <= 1'b0;
            one_seen <= one_go; line_seen <= line_go; one_done <= one_go; line_end <= line_go;
        end
    end
    assign board_fc = 3'd5;

    // Interrupts. The processor goes on while a write to a chip is under way, and may have left its interrupt handler
    // before Paula has taken the request away. So it sees no request until that has had time to
    // arrive, but not forever, if a program writes to the chips all the time.
    logic [6:0] settle;
    logic [9:0] patience;
    logic       to_chips;
    wire        quiet = (to_chips || settle != 0) && patience != '1;
    always_ff @(posedge fast_clk) begin
        ipl <= quiet && board_ipl_n != 3'd0 ? 3'd0 : ~board_ipl_n;
        settle <= to_chips ? '1 : settle - 7'(settle != 0);
        patience <= !(to_chips || settle != 0) ? '0 : patience + 10'(patience != '1);
    end

    // Single operands: to the second-level cache, the configuration registers or the board. -------
    typedef enum logic [2:0] {U_IDLE, U_SORT, U_BOARD, U_CACHE, U_CACHED, U_GFX} single_t;
    single_t     us = U_IDLE;
    logic        p_req, p_take, p_done, p_bytes;
    logic [31:0] ua, uw;
    logic [1:0]  un, ucount;
    logic        uwe, cached_u, config_u, gfx_u;
    logic [63:0] p_line;
    logic [31:0] p_got;
    wire  [31:0] pa = ua + 32'(ucount);
    wire  [1:0]  pn = p_bytes ? 2'd0 : un;
    wire  [1:0]  ulast = un == 2'd2 ? 2'd3 : un;
    wire  [7:0]  p_be = (pn == 2'd0 ? 8'h80 : pn == 2'd1 ? 8'hC0 : 8'hF0) >> pa[2:0];
    wire  [31:0] pw = p_bytes ? uw >> {ulast - ucount, 3'd0} : uw;
    wire  [63:0] p_wdata = {pn == 2'd0 ? {4{pw[7:0]}} : pn == 2'd1 ? {2{pw[15:0]}} : pw, 32'd0} >> {pa[2:0], 3'd0} |
                           (pn == 2'd0 ? {8{pw[7:0]}} : pn == 2'd1 && !pa[0] ? {4{pw[15:0]}} : '0);
    wire  [63:0] p_left = p_line << {pa[2:0], 3'd0};
    logic [3:0]  nibble;
    wire  [31:0] config_q = {2{nibble, 12'hFFF}} << {ua[1:0], 3'd0};
    logic        set_base;
    assign u_idle = us == U_IDLE;
    assign p_req = us == U_CACHE;
    assign gfx_req = us == U_GFX;
    assign {gfx_we, gfx_addr, gfx_size, gfx_wdata} = {uwe, ua[26:0], un, uw};
    always_ff @(posedge fast_clk) begin
        u_ack <= 1'b0;
        case (us)
            U_IDLE: if (u_req && !u_ack && !cpu_rst) begin
                {ua, uw, un, uwe} <= {u_addr, u_wdata, u_size, u_we}; us <= U_SORT; ucount <= '0; p_got <= '0;
                cached_u <= in_fast(u_addr[31:19], on, base) || (in_rom(u_addr[31:19]) && !u_we); config_u <= !(done && gfx_done) && u_addr[31:16] == 16'hFF00;
                gfx_u <= GFX && gfx_on && u_addr[31:27] == gfx_base;
                p_bytes <= {1'b0, u_addr[2:0]} + (4'd1 << u_size) > 4'd8;
            end
            U_SORT:
                if (cached_u) us <= U_CACHE;
                else if (gfx_u) us <= U_GFX;
                else if (config_u) begin
                    us <= U_IDLE; u_ack <= 1'b1; u_err <= 1'b0;
                    u_rdata <= un == 2'd0 ? 32'(config_q[31:24]) : un == 2'd1 ? 32'(config_q[31:16]) : config_q;
                end else begin
                    us <= U_BOARD; one_go <= !one_go; {one_addr, one_wdata, one_size, one_we} <= {ua, uw, un, uwe};
                    to_chips <= uwe && ua[31:21] != '0;
                end
            U_BOARD: if (one_done == one_go) begin
                us <= U_IDLE; u_ack <= 1'b1; u_err <= one_err; u_rdata <= one_rdata; to_chips <= 1'b0;
            end
            U_GFX: if (gfx_ack) begin us <= U_IDLE; u_ack <= 1'b1; u_err <= 1'b0; u_rdata <= gfx_rdata; end
            U_CACHE: if (p_take) us <= U_CACHED;
            default: if (p_done) begin
                p_got <= pn == 2'd0 ? {p_got[23:0], p_left[63:56]} : pn == 2'd1 ? {16'd0, p_left[63:48]} : p_left[63:32];
                ucount <= ucount + 2'd1; us <= U_CACHE;
                if (!p_bytes || ucount == ulast) begin
                    us <= U_IDLE; u_ack <= 1'b1; u_err <= 1'b0;
                    u_rdata <= pn == 2'd0 ? {p_got[23:0], p_left[63:56]} : pn == 2'd1 ? {16'd0, p_left[63:48]} : p_left[63:32];
                    if (!p_bytes && pn == 2'd0) u_rdata <= 32'(p_left[63:56]);
                end
            end
        endcase
        if (cold) begin us <= U_IDLE; to_chips <= 1'b0; end
    end

    // Configuration: registers of one nibble at even addresses. All but the first two read
    // inverted. The second nibble of a byte is 100 above the first.
    always_comb
        case ({ua[7:2], ua[8]})
            7'h00: nibble = done ? 4'b1000 : 4'b1010;      // Zorro III; the first is memory
            7'h01: nibble = done ? 4'b0011 : 4'b0010;      // 128 or 64 MiB, in the larger sizes
            7'h02: nibble = ~(done ? GFX_PRODUCT[7:4] : PRODUCT[7:4]);
            7'h03: nibble = ~(done ? GFX_PRODUCT[3:0] : PRODUCT[3:0]);
            7'h04: nibble = ~4'b0011;                      // larger sizes; Zorro III
            7'h05: nibble = done ? ~4'b0000 : ~4'b0001;    // the system finds out how much memory is there
            7'h08: nibble = ~MANUFACTURER[15:12];
            7'h09: nibble = ~MANUFACTURER[11:8];
            7'h0A: nibble = ~MANUFACTURER[7:4];
            7'h0B: nibble = ~MANUFACTURER[3:0];
            7'h20, 7'h21: nibble = 4'h0;                   // no interrupt pending
            default: nibble = 4'hF;
        endcase
    assign set_base = us == U_SORT && config_u && !cached_u && uwe && ua[1:0] == 2'd0;
    wire [7:0] at_base = un == 2'd0 ? uw[7:0] : un == 2'd1 ? uw[15:8] : uw[31:24];
    always_ff @(posedge fast_clk)
        if (board_reset || reset_out) begin {done, on, base, gfx_on, gfx_base} <= '0; gfx_done <= !GFX; end
        else if (set_base && (ua[7:2] == 6'h11 || ua[7:2] == 6'h13)) begin          // 44: A31..A24; 4C: be quiet
            if (!done) begin done <= 1'b1; on <= !ua[3]; base <= at_base[7:2]; end
            else begin gfx_done <= 1'b1; gfx_on <= !ua[3]; gfx_base <= at_base[7:3]; end
        end

    // The second-level cache. --------------------------------------------------------------------
    // An address in it: bit 26 is set for the Kickstart; the rest is the place in the fast RAM.
    typedef enum logic [3:0] {S_SWEEP, S_SWEEP1, S_SWEEP2, S_IDLE, S_LOOK, S_COMPARE, S_CHECK, S_STREAM, S_MISS, S_SAVE, S_FILL, S_STORE} state_t;
    typedef enum logic [1:0] {K_DATA, K_CODE, K_LINE, K_PART} kind_t;     // K_LINE: a line to write
    state_t       s = S_SWEEP;
    kind_t        kind;
    logic [26:5]  la;
    logic [31:19] top;                    // the rest of a line's address, for the board
    logic [1:0]   first;
    logic         keep, broken;           // it may stay in the cache; the board broke it off
    logic         empty_all;
    logic [2:0]   n;
    logic [255:0] store, saved;
    logic         hit, dirty, wb_busy;
    logic [9:0]   old;                    // the tag of the line that was there
    logic [11:0]  tag_q, tag_d, tag_wa;
    logic         tag_we;
    logic         v1, v2, issue;
    logic [1:0]   b1, b2;
    logic [63:0]  q, dq, data_d;
    logic [7:0]   data_we;
    logic [1:0]   data_beat;
    wire  [11:0]  index = la[16:5];
    wire  [1:0]   place = first + n[1:0];
    fast68k_ram #(12, 12) tags (.clk(fast_clk), .we(tag_we), .wa(index), .wd(tag_d), .ra(index), .q(tag_q));
    for (genvar i = 0; i < 8; i++) begin : lane
        fast68k_ram #(14, 8) data (.clk(fast_clk), .we(data_we[i]), .wa({index, data_beat}), .wd(data_d[8*i +: 8]), .ra({index, place}), .q(q[8*i +: 8]));
    end
    function automatic logic [26:5] map(input logic [31:5] a);
        map = in_rom(a[31:19]) ? {1'b1, 6'd0, a[19], a[18:5]} : {1'b0, a[25:5]};
    endfunction

    logic         from_board, board_tog, read_par;
    logic         beat_there, ended;
    logic [63:0]  beat;
    assign beat_there = from_board ? line_got != board_tog : mem_got[n[1:0]] == read_par;
    assign ended = from_board && line_end == line_go && line_got == board_tog;           // broken off
    assign beat = from_board ? (ended ? '1 : line_rdata) : mem_rdata[n[1:0]];
    wire filling = s == S_FILL && !n[2] && (beat_there || ended);

    assign idle   = s == S_IDLE;
    assign d_ack  = idle;
    assign p_take = idle && !d_req && p_req;
    assign i_ack  = idle && !d_req && !p_req;
    assign issue  = s inside {S_LOOK, S_COMPARE, S_CHECK, S_STREAM, S_SAVE} && !n[2];
    always_comb begin
        tag_we = 1'b0; tag_d = {1'b1, 1'b0, la[26:17]};
        data_we = '0; data_d = beat; data_beat = place;
        case (s)
            S_SWEEP2: begin tag_we = empty_all || tag_q[9]; tag_d = '0; end
            S_CHECK:  if (hit && kind == K_PART && uwe) begin tag_we = 1'b1; tag_d[10] = 1'b1; data_we = p_be; data_d = p_wdata; data_beat = first; end
            S_FILL:   begin
                if (filling && keep) data_we = '1;
                if (n[2] && keep) tag_we = 1'b1;
            end
            S_STORE:  begin tag_we = 1'b1; tag_d[10] = 1'b1; data_we = '1; data_d = store[255 - 64 * n[1:0] -: 64]; end
            default: ;
        endcase
        if (s == S_FILL && broken) tag_d = '0;
    end
    always_ff @(posedge fast_clk) begin
        i_valid <= 1'b0; d_valid <= 1'b0; p_done <= 1'b0;
        v1 <= issue; b1 <= place; v2 <= v1; b2 <= b1; dq <= q;
        if (issue) n <= n + 3'd1;
        if (wb_busy && mem_wrote == mem_write) wb_busy <= 1'b0;
        case (s)
            // Forget everything, or only the Kickstart.
            S_SWEEP:  s <= S_SWEEP1;
            S_SWEEP1: s <= S_SWEEP2;
            S_SWEEP2: begin la[16:5] <= la[16:5] + 12'd1; s <= &la[16:5] && !cold && !warm ? S_IDLE : S_SWEEP; end
            S_IDLE: begin
                n <= '0; v1 <= 1'b0; v2 <= 1'b0; broken <= 1'b0; empty_all <= 1'b0; from_board <= 1'b0;
                keep <= 1'b1;
                if (d_req) begin
                    kind <= d_we ? K_LINE : K_DATA; la <= map(d_addr[31:5]); top <= d_addr[31:19]; first <= d_we ? 2'd0 : d_addr[4:3]; store <= d_wdata; s <= S_LOOK;
                end else if (p_req) begin
                    kind <= K_PART; la <= map(pa[31:5]); top <= pa[31:19]; first <= pa[4:3]; s <= S_LOOK;
                end else if (i_req) begin
                    kind <= K_CODE; la <= map(i_addr); top <= i_addr[31:19]; first <= 2'd0; s <= i_nc ? S_MISS : S_LOOK; keep <= !i_nc;
                    if (i_nc) dirty <= 1'b0;
                end else if (warm) begin s <= S_SWEEP; la[16:5] <= '0; end
            end
            S_LOOK: s <= S_COMPARE;
            S_COMPARE: begin
                hit <= tag_q[11] && tag_q[9:0] == la[26:17]; dirty <= tag_q[11] && tag_q[10]; old <= tag_q[9:0]; s <= S_CHECK;
            end
            S_CHECK: begin
                line_out <= dq;
                if (kind == K_LINE) begin n <= '0; s <= la[26] ? S_IDLE : !hit && dirty ? S_MISS : S_STORE; if (hit) dirty <= 1'b0; end      // nobody writes to the Kickstart
                else if (!hit) begin s <= S_MISS; n <= '0; end
                else if (kind == K_PART) begin s <= S_IDLE; p_done <= 1'b1; p_line <= dq; end
                else begin s <= S_STREAM; d_valid <= kind == K_DATA; i_valid <= kind == K_CODE; end
            end
            S_STREAM: begin
                line_out <= dq; d_valid <= v2 && kind == K_DATA; i_valid <= v2 && kind == K_CODE;
                if (v2 && b2 == first + 2'd3) s <= S_IDLE;
            end
            // The old line may still be on its way to memory from the last time.
            S_MISS: if (!wb_busy) begin
                n <= '0; v1 <= 1'b0; v2 <= 1'b0;
                s <= dirty ? S_SAVE : kind == K_LINE ? S_STORE : S_FILL;
                if (kind != K_LINE) begin
                    if (la[26] || !keep) begin
                        from_board <= 1'b1; line_go <= !line_go; board_tog <= line_got;
                        board_line_addr <= {top, la[18:5], first, 3'd0};
                    end else begin mem_read <= !mem_read; read_par <= !mem_read; mem_addr <= la[25:5]; mem_first <= first; end
                end
            end
            S_SAVE: begin
                if (v2) saved[255 - 64 * b2 -: 64] <= dq;
                if (v2 && b2 == first + 2'd3) begin n <= '0; s <= kind == K_LINE ? S_STORE : S_FILL; end
            end
            S_FILL: begin
                if (filling) begin
                    n <= n + 3'd1; line_out <= beat; d_valid <= kind == K_DATA; i_valid <= kind == K_CODE;
                    if (ended) broken <= 1'b1; else board_tog <= line_got;
                end
                if (n[2]) begin
                    n <= '0; v1 <= 1'b0; v2 <= 1'b0; s <= kind == K_PART ? S_LOOK : S_IDLE;
                    if (dirty) begin mem_write <= !mem_write; wb_busy <= 1'b1; mem_addr <= {old[8:0], index}; mem_wdata <= saved; end
                end
            end
            S_STORE: begin
                n <= n + 3'd1;
                if (n == 3'd3) begin
                    s <= S_IDLE;
                    if (dirty) begin mem_write <= !mem_write; wb_busy <= 1'b1; mem_addr <= {old[8:0], index}; mem_wdata <= saved; end
                end
            end
            default: s <= S_IDLE;
        endcase
        if (cold) begin
            s <= S_SWEEP; la <= '0; empty_all <= 1'b1; wb_busy <= 1'b0; mem_read <= 1'b0; mem_write <= 1'b0; read_par <= 1'b0; v1 <= 1'b0; v2 <= 1'b0; n <= '0;
        end
    end
endmodule
