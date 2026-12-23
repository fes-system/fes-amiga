// SPDX-License-Identifier: GPL-3.0-or-later
// MOS 8520 CIA: two ports, two timers, 24-bit event counter with alarm,
// serial register and interrupt control. tick is the falling edge of E; bus
// accesses commit on it.
module cia8520
(
    input  logic       clk, rst,
    input  logic       tick,
    input  logic       sel, we,          // valid with tick
    input  logic [3:0] rs,
    input  logic [7:0] din,
    output logic [7:0] dout,
    output logic       irq_n,
    input  logic [7:0] pa_i, pb_i,       // pin levels, pull-ups included
    output logic [7:0] pa_o, pa_oe, pb_o, pb_oe,
    output logic       pc_n,             // low for one tick after a PRB access
    input  logic       flag_n, tod,
    input  logic       cnt_i, sp_i,
    output logic       cnt_o, sp_o,      // open drain: 0 pulls the line low
    output logic       sp_dir_out
);
    logic [7:0]  pra, prb, ddra, ddrb, cra, crb, sdr;
    logic [15:0] ta, tb, la, lb;
    logic [4:0]  icr, mask;
    logic        irq;
    wire wr = tick && sel && we;
    wire rd = tick && sel && !we;

    // Ports.
    logic pb6_t, pb7_t, pb6_p, pb7_p;
    always_comb begin
        pa_o = pra; pa_oe = ddra; pb_o = prb; pb_oe = ddrb;
        if (cra[1]) begin pb_o[6] = cra[2] ? pb6_t : pb6_p; pb_oe[6] = 1'b1; end
        if (crb[1]) begin pb_o[7] = crb[2] ? pb7_t : pb7_p; pb_oe[7] = 1'b1; end
    end
    wire [7:0] pa_pin = (pa_o & pa_oe) | (pa_i & ~pa_oe);
    wire [7:0] pb_pin = (pb_o & pb_oe) | (pb_i & ~pb_oe);

    // Input edges.
    logic [2:0] cnt_s, tod_s, flag_s;
    logic       cnt_rise, tod_rise, flag_fall;
    always_ff @(posedge clk)
        if (rst) begin cnt_s <= '1; tod_s <= '1; flag_s <= '1; {cnt_rise, tod_rise, flag_fall} <= '0; end
        else begin
            cnt_s <= {cnt_s[1:0], cnt_i}; tod_s <= {tod_s[1:0], tod}; flag_s <= {flag_s[1:0], flag_n};
            cnt_rise  <= (cnt_rise  && !tick) || (cnt_s[2:1]  == 2'b01);
            tod_rise  <= (tod_rise  && !tick) || (tod_s[2:1]  == 2'b01);
            flag_fall <= (flag_fall && !tick) || (flag_s[2:1] == 2'b10);
        end

    // Timers. A start or a load takes effect one count later.
    logic ta_run, tb_run, ta_uf, tb_uf;
    wire ta_cnt = ta_run && (cra[5] ? cnt_rise : 1'b1);
    wire ta_zero = ta_cnt && ta == 0;
    logic tb_src;
    always_comb
        case (crb[6:5])
            2'b00: tb_src = 1'b1;
            2'b01: tb_src = cnt_rise;
            2'b10: tb_src = ta_zero;
            default: tb_src = ta_zero && cnt_s[1];
        endcase
    wire tb_cnt  = tb_run && tb_src;
    wire tb_zero = tb_cnt && tb == 0;

    // Serial register.
    logic [7:0] sh;
    logic [2:0] sh_cnt;
    logic       sh_busy, sdr_full, cnt_ff, sp_int;
    assign sp_dir_out = cra[6];
    assign cnt_o = cra[6] ? cnt_ff : 1'b1;

    // Event counter.
    logic [23:0] todc, alarm, tod_lat;
    logic        tod_stop, tod_hold, tod_match_q;
    wire tod_match = todc == alarm;

    always_ff @(posedge clk) begin
        if (rst) begin
            {pra, prb, ddra, ddrb, cra, crb, sdr} <= '0; {la, lb, ta, tb} <= '1;
            {icr, mask} <= '0; irq <= 1'b0; {ta_run, tb_run, ta_uf, tb_uf} <= '0;
            {pb6_t, pb7_t, pb6_p, pb7_p} <= '0;
            sh <= '0; sh_cnt <= '0; {sh_busy, sdr_full, sp_int} <= '0; cnt_ff <= 1'b1; sp_o <= 1'b1;
            todc <= '0; alarm <= '0; tod_lat <= '0; tod_stop <= 1'b1; tod_hold <= 1'b0; tod_match_q <= 1'b0;
            pc_n <= 1'b1;
        end else if (tick) begin
            ta_run <= cra[0]; tb_run <= crb[0];
            pb6_p <= ta_zero; pb7_p <= tb_zero;
            pc_n <= !(sel && rs == 4'h1);
            sp_int <= 1'b0;
            if (ta_cnt) ta <= ta_zero ? la : ta - 16'd1;
            if (tb_cnt) tb <= tb_zero ? lb : tb - 16'd1;
            if (ta_zero) begin pb6_t <= ~pb6_t; if (cra[3]) begin cra[0] <= 1'b0; ta_run <= 1'b0; end end
            if (tb_zero) begin pb7_t <= ~pb7_t; if (crb[3]) begin crb[0] <= 1'b0; tb_run <= 1'b0; end end
            if (cra[4]) begin ta <= la; cra[4] <= 1'b0; end
            if (crb[4]) begin tb <= lb; crb[4] <= 1'b0; end

            // Serial: output changes on the falling CNT edge, one bit per two
            // timer A underflows; input samples SP on the rising CNT edge.
            if (cra[6]) begin
                if (ta_zero) begin
                    if (sh_busy) begin
                        cnt_ff <= ~cnt_ff;
                        if (cnt_ff) begin sp_o <= sh[7]; sh <= {sh[6:0], 1'b0}; end
                        else begin
                            sh_cnt <= sh_cnt + 3'd1;
                            if (sh_cnt == 3'd7) begin sp_int <= 1'b1; sh_busy <= 1'b0; end
                        end
                    end
                    if ((!sh_busy || (sh_cnt == 3'd7 && !cnt_ff)) && sdr_full) begin
                        sh <= sdr; sh_busy <= 1'b1; sdr_full <= 1'b0;
                    end
                end
            end else begin
                cnt_ff <= 1'b1; sp_o <= 1'b1; sh_busy <= 1'b0;
                if (cnt_rise) begin
                    sh <= {sh[6:0], sp_i}; sh_cnt <= sh_cnt + 3'd1;
                    if (sh_cnt == 3'd7) begin sdr <= {sh[6:0], sp_i}; sp_int <= 1'b1; end
                end
            end

            if (tod_rise && !tod_stop) todc <= todc + 24'd1;
            tod_match_q <= tod_match;

            // Interrupts: reading ICR clears it, but not what sets on this tick.
            icr <= (rd && rs == 4'hD ? 5'd0 : icr) |
                   {flag_fall, sp_int, tod_match && !tod_match_q, tb_zero, ta_zero};
            irq <= (rd && rs == 4'hD) ? 1'b0 : (irq | (|(icr & mask)));

            if (rd)
                case (rs)
                    4'h8: tod_hold <= 1'b0;
                    4'hA: begin tod_hold <= 1'b1; if (!tod_hold) tod_lat <= todc; end
                    default: ;
                endcase
            if (wr)
                case (rs)
                    4'h0: pra <= din;
                    4'h1: prb <= din;
                    4'h2: ddra <= din;
                    4'h3: ddrb <= din;
                    4'h4: la[7:0] <= din;
                    4'h5: begin
                        la[15:8] <= din;
                        if (!cra[0]) ta <= {din, la[7:0]};
                        if (cra[3]) begin ta <= {din, la[7:0]}; cra[0] <= 1'b1; end
                    end
                    4'h6: lb[7:0] <= din;
                    4'h7: begin
                        lb[15:8] <= din;
                        if (!crb[0]) tb <= {din, lb[7:0]};
                        if (crb[3]) begin tb <= {din, lb[7:0]}; crb[0] <= 1'b1; end
                    end
                    4'h8: if (crb[7]) alarm[7:0] <= din;   else begin todc[7:0] <= din; tod_stop <= 1'b0; end
                    4'h9: if (crb[7]) alarm[15:8] <= din;  else todc[15:8] <= din;
                    4'hA: if (crb[7]) alarm[23:16] <= din; else begin todc[23:16] <= din; tod_stop <= 1'b1; end
                    4'hC: begin sdr <= din; sdr_full <= 1'b1; end
                    4'hD: mask <= din[7] ? mask | din[4:0] : mask & ~din[4:0];
                    4'hE: begin
                        cra <= din;
                        if (din[0] && !cra[0]) pb6_t <= 1'b1;
                        if (din[6] != cra[6]) begin sh_cnt <= '0; sdr_full <= 1'b0; end
                    end
                    4'hF: begin crb <= din; if (din[0] && !crb[0]) pb7_t <= 1'b1; end
                    default: ;
                endcase
        end
    end
    assign irq_n = ~irq;

    wire [23:0] tod_view = tod_hold ? tod_lat : todc;
    always_comb
        case (rs)
            4'h0: dout = pa_pin;
            4'h1: dout = pb_pin;
            4'h2: dout = ddra;
            4'h3: dout = ddrb;
            4'h4: dout = ta[7:0];
            4'h5: dout = ta[15:8];
            4'h6: dout = tb[7:0];
            4'h7: dout = tb[15:8];
            4'h8: dout = tod_view[7:0];
            4'h9: dout = tod_view[15:8];
            4'hA: dout = tod_view[23:16];
            4'hC: dout = sdr;
            4'hD: dout = {irq, 2'b00, icr};
            4'hE: dout = {cra[7:5], 1'b0, cra[3:0]};
            4'hF: dout = {crb[7:5], 1'b0, crb[3:0]};
            default: dout = 8'hFF;
        endcase
    wire unused = &{1'b0, ta_uf, tb_uf};
endmodule
