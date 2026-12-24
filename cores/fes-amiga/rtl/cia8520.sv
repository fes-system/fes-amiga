// SPDX-License-Identifier: GPL-3.0-or-later
// MOS 8520 CIA: two ports, two timers, a 24-bit event counter with alarm, a
// serial register and interrupt control.
//
// tick marks the falling edge of E, which ends one cycle of the chip and
// starts the next. Bus accesses commit on it. The interrupt pin moves on the
// rising edge, in the middle of a cycle.
module cia8520
(
    input  logic       clk, rst,
    input  logic       tick, e_rise,
    input  logic       sel, we,          // valid with tick
    input  logic [3:0] rs,
    input  logic [7:0] din,
    output logic [7:0] dout,
    output logic       irq_n,
    input  logic [7:0] pa_i, pb_i,       // pin levels, pull-ups included
    output logic [7:0] pa_o, pa_oe, pb_o, pb_oe,
    output logic       pc_n,             // low for one cycle after a PRB access
    input  logic       flag_n, tod,
    input  logic       cnt_i, sp_i,
    output logic       cnt_o, sp_o       // open drain: 0 pulls the line low
);
    // Registers, by the number on the RS pins.
    localparam logic [3:0] PRA = 4'h0, PRB = 4'h1, DDRA = 4'h2, DDRB = 4'h3, TALO = 4'h4, TAHI = 4'h5,
        TBLO = 4'h6, TBHI = 4'h7, TODLO = 4'h8, TODMID = 4'h9, TODHI = 4'hA, SDR = 4'hC, ICR = 4'hD,
        CRA = 4'hE, CRB = 4'hF;
    wire wr = tick && sel && we;
    wire rd = tick && sel && !we;

    // Input pins, sampled once per cycle. ----------------------------------------------
    logic [1:0] cnt_s, tod_s, flag_s;
    logic       sp_s;
    always_ff @(posedge clk)
        if (rst) begin cnt_s <= '1; sp_s <= 1'b1; tod_s <= '1; flag_s <= '1; end
        else if (tick) begin
            cnt_s <= {cnt_s[0], cnt_i}; sp_s <= sp_i;
            tod_s <= {tod_s[0], tod};   flag_s <= {flag_s[0], flag_n};
        end
    wire cnt_rise  = cnt_s == 2'b01;
    wire tod_rise  = tod_s == 2'b01;
    wire flag_fall = flag_s == 2'b10;

    // Timers. --------------------------------------------------------------------------
    logic [7:0]  cra, crb;
    logic [15:0] ta, tb;
    logic        ta_uf, tb_uf, ta_pb, tb_pb, ta_run, tb_run, b_pulse;
    always_comb
        case (crb[6:5])
            2'b00: b_pulse = 1'b1;
            2'b01: b_pulse = cnt_rise;
            2'b10: b_pulse = ta_uf;
            default: b_pulse = ta_uf && cnt_s[0];
        endcase
    cia_timer timer_a (.clk, .rst, .tick, .pulse(!cra[5] || cnt_rise), .wr_lo(wr && rs == TALO),
        .wr_hi(wr && rs == TAHI), .wr_ctl(wr && rs == CRA), .din, .count(ta), .running(ta_run),
        .underflow(ta_uf), .pb(ta_pb));
    cia_timer timer_b (.clk, .rst, .tick, .pulse(b_pulse), .wr_lo(wr && rs == TBLO),
        .wr_hi(wr && rs == TBHI), .wr_ctl(wr && rs == CRB), .din, .count(tb), .running(tb_run),
        .underflow(tb_uf), .pb(tb_pb));

    // Ports. ---------------------------------------------------------------------------
    logic [7:0] pra, prb, ddra, ddrb;
    always_comb begin
        pa_o = pra; pa_oe = ddra; pb_o = prb; pb_oe = ddrb;
        if (cra[1]) begin pb_o[6] = ta_pb; pb_oe[6] = 1'b1; end
        if (crb[1]) begin pb_o[7] = tb_pb; pb_oe[7] = 1'b1; end
    end
    wire [7:0] pa_pin = (pa_o & pa_oe) | (pa_i & ~pa_oe);
    wire [7:0] pb_pin = (pb_o & pb_oe) | (pb_i & ~pb_oe);

    // Serial register. -----------------------------------------------------------------
    logic [7:0] sdr, sh;
    logic [2:0] sh_cnt;
    logic       sh_busy, sdr_full, cnt_ff, sp_ff, out_done;
    logic [1:0] in_done;                 // a byte came in one or two cycles ago
    wire        sp_int = out_done || in_done[1];
    // SP keeps the last bit sent, and is low before the first. An Amiga answers
    // its keyboard by switching the port to output for a moment.
    assign cnt_o = !cra[6] || cnt_ff;
    assign sp_o  = !cra[6] || sp_ff;

    // Event counter. It counts eight cycles after it has seen the edge. The carry
    // into the upper twelve bits takes one more cycle. In between, the alarm can
    // match a value that was never counted: the chip's well-known alarm bug. The
    // alarm reaches the interrupt register two cycles after the match.
    logic [23:0] todc, alarm, tod_lat;
    logic [7:0]  tod_wait;
    logic [1:0]  tod_alarm;
    logic        tod_carry, tod_stop, tod_hold, tod_match_q;
    wire         tod_match = todc == alarm;
    wire [23:0]  tod_view = tod_hold ? tod_lat : todc;

    // Interrupts. ----------------------------------------------------------------------
    // The pin falls in the middle of the second cycle after the event.
    logic [4:0] icr, mask;
    logic       irq, irq_next;
    assign irq_n = !irq;

    always_ff @(posedge clk) begin
        if (rst) begin
            {pra, prb, ddra, ddrb, cra, crb, sdr} <= '0;
            {icr, mask} <= '0; irq <= 1'b0; irq_next <= 1'b0;
            sh <= '0; sh_cnt <= '0; {sh_busy, sdr_full, out_done} <= '0; cnt_ff <= 1'b1; sp_ff <= 1'b0; in_done <= '0;
            todc <= '0; alarm <= '0; tod_lat <= '0; tod_stop <= 1'b1; tod_hold <= 1'b0; tod_match_q <= 1'b0;
            tod_wait <= '0; tod_carry <= 1'b0; tod_alarm <= '0;
            pc_n <= 1'b1;
        end else if (e_rise) begin
            irq <= irq || irq_next;
        end else if (tick) begin
            pc_n <= !(sel && rs == PRB);

            // Serial: output changes on the falling CNT edge, one bit per two
            // timer A underflows; input samples SP on the rising CNT edge. A
            // complete byte reaches SDR two cycles later, unless the port has been
            // switched to output by then. The interrupt comes in any case.
            out_done <= 1'b0; in_done <= {in_done[0], 1'b0};
            if (cra[6]) begin
                if (ta_uf) begin
                    if (sh_busy) begin
                        cnt_ff <= ~cnt_ff;
                        if (cnt_ff) begin sp_ff <= sh[7]; sh <= {sh[6:0], 1'b0}; end
                        else begin
                            sh_cnt <= sh_cnt + 3'd1;
                            if (sh_cnt == 3'd7) begin out_done <= 1'b1; sh_busy <= 1'b0; end
                        end
                    end
                    if ((!sh_busy || (sh_cnt == 3'd7 && !cnt_ff)) && sdr_full) begin
                        sh <= sdr; sh_busy <= 1'b1; sdr_full <= 1'b0;
                    end
                end
            end else begin
                cnt_ff <= 1'b1; sh_busy <= 1'b0;
                if (cnt_rise) begin
                    sh <= {sh[6:0], sp_s}; sh_cnt <= sh_cnt + 3'd1;
                    if (sh_cnt == 3'd7) in_done[0] <= 1'b1;
                end
                if (in_done[1]) sdr <= sh;
            end

            tod_wait <= {tod_wait[6:0], tod_rise};
            tod_carry <= 1'b0;
            if (tod_wait[7] && !tod_stop) {tod_carry, todc[11:0]} <= {1'b0, todc[11:0]} + 13'd1;
            if (tod_carry) todc[23:12] <= todc[23:12] + 12'd1;
            tod_match_q <= tod_match;
            tod_alarm <= {tod_alarm[0], tod_match && !tod_match_q};

            // Reading ICR clears it, but not what is set in this very cycle.
            icr <= (rd && rs == ICR ? 5'd0 : icr) |
                   {flag_fall, sp_int, tod_alarm[1], tb_uf, ta_uf};
            irq_next <= |(icr & mask);
            if (rd && rs == ICR) begin irq <= 1'b0; irq_next <= 1'b0; end

            if (rd)
                case (rs)
                    TODLO: tod_hold <= 1'b0;
                    TODHI: if (!crb[7]) begin tod_hold <= 1'b1; if (!tod_hold) tod_lat <= todc; end
                    default: ;
                endcase
            if (wr)
                case (rs)
                    PRA:  pra <= din;
                    PRB:  prb <= din;
                    DDRA: ddra <= din;
                    DDRB: ddrb <= din;
                    TODLO:  if (crb[7]) alarm[7:0] <= din;   else begin todc[7:0] <= din; tod_stop <= 1'b0; end
                    TODMID: if (crb[7]) alarm[15:8] <= din;  else todc[15:8] <= din;
                    TODHI:  if (crb[7]) alarm[23:16] <= din; else begin todc[23:16] <= din; tod_stop <= 1'b1; end
                    SDR:  begin sdr <= din; sdr_full <= 1'b1; end
                    ICR:  mask <= din[7] ? mask | din[4:0] : mask & ~din[4:0];
                    CRA: begin
                        cra <= din;
                        if (din[6] != cra[6]) begin sh_cnt <= '0; sdr_full <= 1'b0; end
                    end
                    CRB: crb <= din;
                    default: ;
                endcase
        end
    end

    always_comb
        case (rs)
            PRA:    dout = pa_pin;
            PRB:    dout = pb_pin;
            DDRA:   dout = ddra;
            DDRB:   dout = ddrb;
            TALO:   dout = ta[7:0];
            TAHI:   dout = ta[15:8];
            TBLO:   dout = tb[7:0];
            TBHI:   dout = tb[15:8];
            TODLO:  dout = tod_view[7:0];
            TODMID: dout = tod_view[15:8];
            TODHI:  dout = tod_view[23:16];
            SDR:    dout = sdr;
            ICR:    dout = {irq, 2'b00, icr};
            CRA:    dout = {1'b0, cra[6:5], 1'b0, cra[3:1], ta_run};
            CRB:    dout = {crb[7:5], 1'b0, crb[3:1], tb_run};
            default: dout = 8'hFF;
        endcase
endmodule

// One interval timer with its latch. A count takes three cycles to get from the
// input to the counter. An underflow is noticed one cycle early, when the
// counter reaches zero while another count is on its way: that count reloads
// the counter instead of decrementing it, so the period is latch + 1 and a
// timer that counts cycles never reads as zero.
module cia_timer
(
    input  logic        clk, rst, tick,
    input  logic        pulse,                  // something to count in this cycle
    input  logic        wr_lo, wr_hi, wr_ctl,   // with tick
    input  logic [7:0]  din,
    output logic [15:0] count,
    output logic        running,
    output logic        underflow,              // valid with tick
    output logic        pb                      // level for the port B pin
);
    logic [15:0] latch;
    logic        oneshot, toggle_mode, toggle, pulsed;
    logic        step1, step2;                  // counts on their way
    logic        load;
    wire  [15:0] stepped = count - 16'(step2);
    assign underflow = step1 && stepped == 0;
    assign pb = toggle_mode ? toggle : pulsed;

    always_ff @(posedge clk) begin
        if (rst) begin
            latch <= '1; count <= '1; load <= 1'b0; step1 <= 1'b0; step2 <= 1'b0;
            {running, oneshot, toggle_mode, toggle, pulsed} <= '0;
        end else if (tick) begin
            step1 <= running && pulse;
            step2 <= step1;
            count <= stepped;
            load <= 1'b0;
            pulsed <= underflow;
            if (underflow) begin
                toggle <= !toggle;
                if (oneshot) begin running <= 1'b0; step1 <= 1'b0; end
            end
            if (underflow || load) begin count <= latch; step2 <= 1'b0; end

            if (wr_lo) latch[7:0] <= din;
            if (wr_hi) begin
                latch[15:8] <= din;
                // A stopped timer takes the new value at once. In one-shot mode the
                // write also starts the timer, or starts it again.
                load <= !running || oneshot;
                if (oneshot) running <= 1'b1;
            end
            if (wr_ctl) begin
                {oneshot, toggle_mode, running} <= {din[3], din[2], din[0]};
                load <= din[4];
                if (din[0] && !running) toggle <= 1'b1;
            end
        end
    end
endmodule
