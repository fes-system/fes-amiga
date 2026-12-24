// SPDX-License-Identifier: GPL-3.0-or-later
// The A500's analogue audio path: a fixed first-order low-pass at 4.4 kHz and
// the second-order "LED" low-pass at 3.1 kHz (Q 0.66) that CIA A switches.
// Both run at one step every eight colour clocks, about 443 kHz, with
// shift-and-add coefficients:
//   one pole:       a = 1/16 - 1/512                   4.41 kHz
//   state variable: f = 45/1024, 1/Q = 1 + 1/2 + 1/64  3.10 kHz, Q 0.66
module a500_audio
(
    input  logic               clk, rst,
    input  logic               cck_end,
    input  logic               led_filter,       // on while the power LED is bright
    input  logic signed [14:0] in_l, in_r,
    output logic signed [15:0] out_l, out_r
);
    typedef logic signed [31:0] acc_t;           // Q17.14 with headroom
    logic [2:0] div;
    wire step = cck_end && div == 3'd7;
    acc_t p [2], low [2], band [2];
    acc_t in_q [2];
    always_comb begin
        in_q[0] = acc_t'(in_l) <<< 14;
        in_q[1] = acc_t'(in_r) <<< 14;
    end
    function automatic acc_t f_of(input acc_t v);
        return (v >>> 5) + (v >>> 7) + (v >>> 8) + (v >>> 10);
    endfunction
    function automatic logic signed [15:0] sat(input acc_t v);
        acc_t w;
        w = v >>> 13;                             // the 15-bit sum fills 16 bits
        if (w > 32'sd32767) return 16'sd32767;
        if (w < -32'sd32768) return -16'sd32768;
        return w[15:0];
    endfunction
    acc_t d [2], high [2], low_n [2];
    always_comb
        for (int c = 0; c < 2; c++) begin
            d[c]     = in_q[c] - p[c];
            low_n[c] = low[c] + f_of(band[c]);
            high[c]  = p[c] - low_n[c] - band[c] - (band[c] >>> 1) - (band[c] >>> 6);
        end
    always_ff @(posedge clk)
        if (rst) begin
            div <= '0; out_l <= '0; out_r <= '0;
            for (int c = 0; c < 2; c++) begin p[c] <= '0; low[c] <= '0; band[c] <= '0; end
        end else begin
            if (cck_end) div <= div + 3'd1;
            if (step) begin
                for (int c = 0; c < 2; c++) begin
                    p[c]    <= p[c] + (d[c] >>> 4) - (d[c] >>> 9);
                    low[c]  <= low_n[c];
                    band[c] <= band[c] + f_of(high[c]);
                end
                out_l <= sat(led_filter ? low[0] : p[0]);
                out_r <= sat(led_filter ? low[1] : p[1]);
            end
        end
endmodule
