// SPDX-License-Identifier: GPL-3.0-or-later
// A processor card for the A1200: a 68030 with its MMU at twice the speed of the board's
// 68EC020, and 64 MiB of 32-bit fast RAM beside it. The A1200 (a1200_machine.sv) is the same
// as without the card and sees a 68EC020's bus cycles. With FPU there is a 68882, too.
//
// cpu_clk is twice clk, and they rise together. The falling edges of the 68030's clock are those
// that both have, so what goes between the card and the board has a whole clock of clk.
//
//   00000000-00FFFFFF  the board, on its own 14 MHz bus
//   00E80000-00E8FFFF  the fast RAM's configuration (AUTOCONFIG) until it has an address
//   a 64 MiB block     fast RAM, where the operating system puts it
// Everything else ends at once and reads as ones.
//
// The caches get fast RAM and the Kickstart, and nothing else of the board: the chips write to
// chip RAM behind the processor's back.
//
// A4000 makes it that machine's processor card, with the rest of the fast RAM's side of its main
// board (a1200_machine.sv has the other). Every address that is not the fast RAM's goes to the
// board, whose Fat Gary ends the cycle. The memory chip is divided:
//   07000000-07FFFFFF  16 MiB on the main board, as much as an A4000 takes
//   FF000000-FF00FFFF  the configuration of a Zorro III board until it has an address
//   a 64 MiB block     that board's 48 MiB from its start on; the last quarter is empty
//
// The fast RAM is a Zorro III board to the operating system, because a Zorro II one can't be
// larger than 8 MiB. The manufacturer and product numbers are those of the other boards here.
module a1230_card #(
    parameter bit FPU = 1'b0,
    parameter bit A4000 = 1'b0
) (
    input  logic        clk, cpu_clk,
    input  logic        rst,              // on clk
    input  logic        phase0,           // changes with every clk; the board's processor clock falls when it is 0

    // The A1200's processor bus, on clk.
    input  logic        board_reset_in_n,
    output logic        board_reset_out,
    output logic [23:0] board_addr,
    output logic        board_beyond,     // A31 to A24 are not all 0; only for the A4000
    output logic        board_as_n, board_rw,
    output logic [2:0]  board_fc,
    output logic [1:0]  board_siz,
    output logic [31:0] board_dout,
    input  logic [31:0] board_din,
    input  logic [1:0]  board_dsack_n,
    input  logic        board_berr_n,
    input  logic [2:0]  board_ipl_n,

    // Fast RAM, on cpu_clk. A request lasts as long as the bus cycle. The memory reads whole lines
    // of 16 bytes and keeps the last one. fast_valid says which of its long words are there; the
    // data follows within a third of a clk. fast_taken: the write is on its way.
    output logic        fast_read, fast_write,
    output logic [25:2] fast_addr,
    output logic [3:0]  fast_be,          // bit 3 is the byte with the lowest address
    output logic [31:0] fast_wdata,
    input  logic        fast_hit,         // a read, and the line is its own
    input  logic [3:0]  fast_valid,
    input  logic [31:0] fast_line [4],
    input  logic        fast_taken,

    output logic        halted
);
    localparam logic [15:0] MANUFACTURER = 16'd2011;
    localparam logic [7:0]  PRODUCT = 8'd81;

    // Clocks. phase0 changes at the edges that both clocks have. -------------------------
    logic phase0_q = 1'b0, en_p = 1'b0;
    always_ff @(posedge cpu_clk) begin
        phase0_q <= phase0;
        en_p <= phase0 == phase0_q;       // the next edge is not one of both: the processor's clock rises
    end

    // The processor. ---------------------------------------------------------------------
    logic [31:0] addr, din, dout;
    logic [2:0]  fc;
    logic [1:0]  siz, dsack_n;
    logic        as_n, ds_n, rw, sterm_n, ciin_n, berr_n, avec_n, reset_out;
    m68030 #(.COPROCESSOR(FPU)) cpu (.clk(cpu_clk), .rst, .clk_en_p(en_p), .clk_en_n(!en_p), .addr, .fc, .siz, .as_n, .ds_n, .rw, .rmc_n(),
        .data_in(din), .data_out(dout), .data_oe(), .dsack_n, .berr_n, .avec_n, .sterm_n, .ciin_n, .cback_n(1'b0), .cbreq_n(),
        .ciout_n(), .ipl_n(board_ipl_n), .br_n(1'b1), .bg_n(), .bus_oe(), .cdis_n(1'b1), .reset_in_n(board_reset_in_n),
        .halt_in_n(board_reset_in_n), .reset_out, .halt_out(halted));
    assign board_reset_out = reset_out;

    // The cycle on the bus. The address leaves the MMU just in time for AS, so everything works
    // from a copy that is there from AS on.
    logic [31:0] a, wdata;
    logic [2:0]  a_fc;
    logic [1:0]  a_siz;
    logic        a_rw;
    always_ff @(posedge cpu_clk) {a, a_fc, a_siz, a_rw, wdata} <= {addr, fc, siz, rw, dout};
    wire cpu_space = a_fc == 3'd7;
    wire cycle     = !as_n && !cpu_space;

    logic       done, on;                 // the fast RAM has its address, or was told to be quiet
    logic [5:0] base;                     // A31..A26
    wire is_zorro  = on && a[31:26] == base && !(A4000 && a[25:24] == 2'b11);
    wire is_fast   = is_zorro || (A4000 && a[31:24] == 8'h07);
    wire is_config = !done && a[31:16] == (A4000 ? 16'hFF00 : 16'h00E8);
    wire is_board  = A4000 ? !is_fast && !is_config : a[31:24] == 8'd0 && !is_config;

    always_comb begin
        case (a_siz)
            2'd1:    fast_be = 4'b1000;
            2'd2:    fast_be = 4'b1100;
            2'd3:    fast_be = 4'b1110;
            default: fast_be = 4'b1111;
        endcase
        fast_be = fast_be >> a[1:0];
    end
    assign fast_read  = cycle && is_fast && a_rw;
    assign fast_write = cycle && is_fast && !a_rw;
    assign fast_addr  = a[25:2];
    assign fast_wdata = wdata;

    // Synchronous cycles and bursts from fast RAM. Each STERM is for one long word, whose data
    // the processor takes half a clock later.
    logic [1:0] beat, word;
    wire  [1:0] next = a[3:2] + beat;
    assign sterm_n = !((fast_hit && fast_valid[next]) || fast_taken);
    always_ff @(posedge cpu_clk)
        if (en_p) begin
            word <= next;
            beat <= as_n ? 2'd0 : beat + {1'b0, !sterm_n};
        end

    // The board's bus: a 68EC020's cycle on the 14 MHz clock, and its answer one clk later. ----
    typedef enum logic [1:0] {B_IDLE, B_WAIT, B_DATA} bridge_t;
    bridge_t     bridge;
    logic        answered, failed;        // failed: the answer is a bus error
    logic [1:0]  answer_n;
    logic [31:0] answer;
    always_ff @(posedge clk)
        if (rst || !board_reset_in_n) begin
            bridge <= B_IDLE; board_as_n <= 1'b1; board_beyond <= 1'b0; answered <= 1'b0;
        end else begin
            if (as_n) answered <= 1'b0;
            case (bridge)
                B_IDLE: if (cycle && is_board && !answered && !phase0) begin
                    bridge <= B_WAIT; board_as_n <= 1'b0;
                    {board_addr, board_rw, board_fc, board_siz, board_dout} <= {a[23:0], a_rw, a_fc, a_siz, wdata};
                    board_beyond <= A4000 && a[31:24] != 8'd0;
                end
                B_WAIT: if (!phase0 && (board_dsack_n != 2'b11 || !board_berr_n)) begin
                    bridge <= B_DATA; answer_n <= board_dsack_n; failed <= !board_berr_n;
                end
                default: begin
                    answered <= 1'b1;             // seen one clk later, and its data another one later
                    if (!phase0) begin
                        bridge <= B_IDLE; board_as_n <= 1'b1; answer <= board_din;
                    end
                end
            endcase
        end

    // The FPU: coprocessor 1, a 32-bit port on the processor's own bus. -------------------
    logic        fpu_ready;
    logic [31:0] fpu_out;
    wire is_fpu = FPU && cpu_space && a[19:13] == {4'h2, 3'd1};
    generate if (FPU) begin : fpu
        logic reset;
        always_ff @(posedge cpu_clk) reset <= rst || !board_reset_in_n || reset_out;
        m68882 chip (.clk(cpu_clk), .rst(reset), .cs(is_fpu && !as_n && (a_rw || !ds_n)), .rw(a_rw), .addr(a[4:0]), .wdata,
            .rdata(fpu_out), .ready(fpu_ready));
    end else begin : no_fpu
        assign {fpu_ready, fpu_out} = '0;
        wire unused = ds_n;
    end endgenerate

    // How a cycle ends, and its data. Interrupts have automatic vectors. An FPU that isn't there
    // ends in a bus error, as on a card with an empty socket. --------
    logic [3:0] nibble;
    always_comb begin
        dsack_n = 2'b11;
        if (cycle && !is_fast) dsack_n = !is_board ? 2'b00 : answered && !failed ? answer_n : 2'b11;
        if (is_fpu && fpu_ready) dsack_n = 2'b00;
    end
    wire iack = !as_n && cpu_space && a[19:16] == 4'hF;
    assign avec_n = !iack;
    assign berr_n = !(!as_n && cpu_space && a[19:16] != 4'hF && !is_fpu) && !(cycle && is_board && answered && failed);
    assign ciin_n = is_fast || (a[31:19] == 13'b0_0000_0001_1111);
    always_comb begin
        if (is_fpu)         din = fpu_out;
        else if (is_fast)   din = fast_line[word];
        else if (is_board)  din = answer;
        else if (is_config) din = {2{nibble, 12'hFFF}};
        else                din = '1;
    end

    // Configuration: registers of one nibble at even addresses. All but the first two read
    // inverted. It takes effect when the bus cycle ends. In the A4000's configuration space the
    // second nibble of a byte is 100 above the first, and not 2.
    always_comb
        case ({a[7:2], A4000 ? a[8] : a[1]})
            7'h00: nibble = 4'b1010;                       // Zorro III, memory
            7'h01: nibble = 4'b0010;                       // 64 MiB, in the larger sizes
            7'h02: nibble = ~PRODUCT[7:4];
            7'h03: nibble = ~PRODUCT[3:0];
            7'h04: nibble = ~4'b0011;                      // larger sizes; Zorro III
            7'h05: nibble = A4000 ? ~4'b0001 : ~4'b0000;   // the system finds out how much is there, or all of it is
            7'h08: nibble = ~MANUFACTURER[15:12];
            7'h09: nibble = ~MANUFACTURER[11:8];
            7'h0A: nibble = ~MANUFACTURER[7:4];
            7'h0B: nibble = ~MANUFACTURER[3:0];
            7'h20, 7'h21: nibble = 4'h0;                   // no interrupt pending
            default: nibble = 4'hF;
        endcase
    logic set, quiet;
    always_ff @(posedge cpu_clk)
        if (rst || !board_reset_in_n || reset_out) {done, on, set, quiet, base} <= '0;
        else begin
            if (cycle && is_config && !a_rw)
                case (a[7:2])
                    6'h11:   begin set <= 1'b1; base <= wdata[31:26]; end      // 44: A31..A24
                    6'h13:   quiet <= 1'b1;                                    // 4C
                    default: ;
                endcase
            if (as_n && (set || quiet)) begin
                {set, quiet} <= '0; done <= 1'b1; on <= set;
            end
        end
endmodule
