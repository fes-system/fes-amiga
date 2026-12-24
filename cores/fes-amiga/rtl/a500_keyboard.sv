// SPDX-License-Identifier: GPL-3.0-or-later
// The keyboard's microcontroller, seen from the KCLK and KDAT lines.
//
// A code goes out most significant bit first, but bit 7, which is the up/down
// flag of a key, comes last. A low line means 1. Each bit has 20 us of
// setup, 20 us of low clock and 20 us of high clock. The computer answers a
// byte by pulling KDAT low; without an answer in 143 ms the keyboard clocks
// out single 1 bits until it gets one, then sends F9 and repeats the byte.
module a500_keyboard
(
    input  logic       clk, rst,
    input  logic       cck_end,
    // Key events: raw key code and released flag, one clock with valid. An
    // event is refused while ready is low.
    input  logic       key_valid,
    input  logic [6:0] key_code,
    input  logic       key_up,
    output logic       key_ready,
    output logic       kclk,            // to CIA A CNT
    output logic       kdat,            // open drain, to CIA A SP
    input  logic       kdat_line,       // KDAT as it is on the wire
    output logic       caps_led,
    output logic       reset_combo      // Control and both Amiga keys are down
);
    localparam logic [19:0] T20US = 20'd71, T143MS = 20'd507200;
    localparam logic [7:0] C_LOST = 8'hF9, C_INIT = 8'hFD, C_TERM = 8'hFE;

    // Sixteen-event FIFO. Caps Lock sends one code per press: down when its
    // light goes on, up when it goes off.
    logic [7:0] fifo [16];
    logic [3:0] wp, rp;
    logic       caps;
    wire        full  = wp + 4'd1 == rp;
    wire        empty = wp == rp;
    wire        is_caps = key_code == 7'h62;
    assign key_ready = !full;
    assign caps_led  = caps;
    logic [2:0] combo;
    assign reset_combo = &combo;

    typedef enum logic [2:0] {S_SETUP, S_LOW, S_HIGH, S_ACK, S_ACK_END, S_NEXT} state_t;
    typedef enum logic [2:0] {P_SYNC, P_INIT, P_TERM, P_RUN, P_RESYNC, P_LOST} phase_t;
    state_t      state;
    phase_t      what, after;          // sent last; and what a repeated byte was
    logic [19:0] timer;
    logic [7:0]  byte_q, sh;
    logic [2:0]  bit_n;
    logic        single;               // clocking a lone synchronisation bit
    logic [1:0]  line_s;

    always_ff @(posedge clk) begin
        if (rst) begin
            wp <= '0; rp <= '0; caps <= 1'b0; combo <= '0;
            state <= S_SETUP; what <= P_SYNC; after <= P_SYNC; timer <= T143MS; byte_q <= '1; sh <= '1; bit_n <= '0;
            single <= 1'b1; kclk <= 1'b1; kdat <= 1'b1; line_s <= '1;
        end else begin
            line_s <= {line_s[0], kdat_line};
            if (key_valid) begin
                case (key_code)
                    7'h63: combo[0] <= !key_up;
                    7'h66: combo[1] <= !key_up;
                    7'h67: combo[2] <= !key_up;
                    default: ;
                endcase
                if (!full && !(is_caps && key_up)) begin
                    fifo[wp] <= {is_caps ? caps : key_up, key_code};
                    wp <= wp + 4'd1;
                    if (is_caps) caps <= !caps;
                end
            end
            if (cck_end) begin
                if (timer != 0) timer <= timer - 20'd1;
                case (state)
                    S_SETUP: if (timer == 0) begin
                        kclk <= 1'b0; timer <= T20US; state <= S_LOW;
                    end
                    S_LOW: if (timer == 0) begin
                        kclk <= 1'b1; timer <= T20US; state <= S_HIGH;
                    end
                    S_HIGH: if (timer == 0) begin
                        if (single || bit_n == 3'd7) begin
                            kdat <= 1'b1; timer <= T143MS; state <= S_ACK;
                        end else begin
                            bit_n <= bit_n + 3'd1; sh <= {sh[6:0], 1'b0};
                            kdat <= !sh[6]; timer <= T20US; state <= S_SETUP;
                        end
                    end
                    S_ACK:
                        if (!line_s[1]) state <= S_ACK_END;
                        else if (timer == 0) begin
                            // No answer: resynchronise.
                            if (!single) begin
                                if (what != P_LOST) after <= what;
                                what <= P_RESYNC;
                            end
                            single <= 1'b1; kdat <= 1'b0; timer <= T20US; state <= S_SETUP;
                        end
                    S_ACK_END: if (line_s[1]) begin timer <= T20US; state <= S_NEXT; end
                    S_NEXT: if (timer == 0) begin
                        single <= 1'b0; bit_n <= '0;
                        case (what)
                            P_SYNC:   begin start(C_INIT); byte_q <= C_INIT; what <= P_INIT; end
                            P_INIT:   begin start(C_TERM); byte_q <= C_TERM; what <= P_TERM; end
                            P_RESYNC: begin start(C_LOST); what <= P_LOST; end
                            P_LOST:   begin start(byte_q); what <= after; end
                            default: if (!empty) begin
                                byte_q <= fifo[rp]; start(fifo[rp]);
                                rp <= rp + 4'd1; what <= P_RUN;
                            end
                        endcase
                    end
                    default: state <= S_NEXT;
                endcase
            end
        end
    end
    task automatic start(input logic [7:0] code);
        sh <= {code[6:0], code[7]}; kdat <= !code[6]; timer <= T20US; state <= S_SETUP;
    endtask
endmodule
