// SPDX-License-Identifier: GPL-3.0-or-later
// One Paula audio channel: the published five-state machine (Hardware
// Reference Manual, figure 5-8). The states keep the manual's binary names.
//
// Starting DMA costs one word: the fetch in state 001 still uses the old
// pointer. The length counter takes it in place of the first real word, which
// goes uncounted in state 101. A request made while the counter stands at one
// is for the last word of the block, and Agnus reloads the pointer after it.
//
// INTREQ gets the interrupt one slot after the state change that raises it.
// Photos of a real A500 running vAmigaTS dmatim1-6 and audtim3-4 show this:
// handlers that would have made it by a single slot come an instruction later.
// The photo of dmatim2 also shows what happens to an interrupt that is still due
// when the channel stops: it comes as the DMA is switched on again.
module paula_audio
(
    input  logic        clk, rst,
    input  logic        cck_end,
    input  logic        on,             // DMA enabled for this channel
    input  logic        int_pending,    // this channel's INTREQ bit
    input  logic [2:0]  reg_sel,        // word within the channel's block
    input  logic        reg_we,
    input  logic [15:0] cdb,
    input  logic        av, ap,         // this channel modulates the next one
    input  logic        mod_vol_we, mod_per_we,  // from the previous channel
    input  logic [15:0] mod_data,
    output logic        out_vol_we, out_per_we,
    output logic [15:0] out_data,
    output logic        dma_req, dma_rst, // held until taken
    input  logic        dma_taken,
    output logic        int_req,        // one clock
    output logic signed [7:0] sample,
    output logic [6:0]  volume
);
    typedef enum logic [2:0] {S_IDLE = 3'b000, S_001 = 3'b001, S_101 = 3'b101, S_010 = 3'b010, S_011 = 3'b011} state_t;
    state_t      state;
    logic [15:0] len_q, len_cnt, per_q, per_cnt, dat_q, buffer;
    logic [6:0]  vol_q;
    logic        intreq2, int_wait;

    // The registers are latches: a value written in this slot is the one that
    // the counters load at its end.
    wire dat_we = reg_we && reg_sel == 3'd5;
    wire [15:0] len = reg_we && reg_sel == 3'd2 ? cdb : len_q;
    wire [15:0] per = mod_per_we ? mod_data : reg_we && reg_sel == 3'd3 ? cdb : per_q;
    wire [6:0]  vol = mod_vol_we ? mod_data[6:0] : reg_we && reg_sel == 3'd4 ? cdb[6:0] : vol_q;
    wire [15:0] dat = dat_we ? cdb : dat_q;
    wire len_fin = len_cnt == 16'd1;
    wire last    = state[1] && on && dat_we && len_fin;
    wire per_fin = per_cnt == 16'd1;
    wire napnav  = av || !ap;
    assign out_data = dat_q;
    assign sample   = (av || ap || state[1] == 1'b0) ? 8'sd0 : signed'(state == S_010 ? buffer[15:8] : buffer[7:0]);

    // to_010: load the output buffer and start the high byte.
    logic to_010, to_011;
    assign to_010 = cck_end && ((state == S_IDLE && !on && dat_we && !int_pending) ||
                                (state == S_101 && on && dat_we) ||
                                (state == S_011 && per_fin && (on || !int_pending)));
    assign to_011 = cck_end && state == S_010 && per_fin;
    // Ask for the next word: at the start, for each of the first two words,
    // and whenever a word begins to play (its low byte with period modulation).
    logic request;
    always_comb
        case (state)
            S_IDLE:  request = on;
            S_001:   request = on && dat_we;
            S_101:   request = on && dat_we && napnav;
            S_010:   request = on && per_fin && ap;
            S_011:   request = on && per_fin && napnav;
            default: request = 1'b0;
        endcase
    assign out_vol_we = to_010 && av;
    assign out_per_we = (to_011 && ap) || (to_010 && ap && !av);

    always_ff @(posedge clk) begin
        int_req <= 1'b0;
        if (rst) begin
            int_wait <= 1'b0;
            state <= S_IDLE; {len_q, len_cnt, per_q, per_cnt, dat_q, buffer} <= '0;
            {vol_q, volume} <= '0; {intreq2, dma_req, dma_rst} <= '0;
        end else begin
            if (dma_taken) {dma_req, dma_rst} <= '0;
            if (cck_end) begin
                int_req <= int_wait; int_wait <= 1'b0;
                if (state[1]) per_cnt <= per_cnt - 16'd1;
                if (request) begin dma_req <= 1'b1; dma_rst <= len_fin || state == S_IDLE; end
                {len_q, per_q, vol_q, dat_q} <= {len, per, vol, dat};

                // The last word of the block brings an interrupt when the next
                // word begins to play, which may be in this very slot.
                if (last) begin len_cnt <= len; intreq2 <= 1'b1; end
                else if (state[1] && on && dat_we) len_cnt <= len_cnt - 16'd1;
                case (state)
                    S_IDLE:
                        if (on) begin
                            state <= S_001; len_cnt <= len; int_wait <= intreq2; intreq2 <= 1'b0;
                        end else if (to_010) int_wait <= 1'b1;
                    S_001:
                        if (!on) state <= S_IDLE;
                        else if (dat_we) begin
                            state <= S_101; int_wait <= 1'b1;
                            if (!len_fin) len_cnt <= len_cnt - 16'd1;
                        end
                    S_101:
                        if (!on) state <= S_IDLE;
                    S_010:
                        if (per_fin) begin
                            state <= S_011; per_cnt <= per;
                            if (ap) begin
                                int_wait <= !on || intreq2 || last;
                                if (on) intreq2 <= 1'b0;
                            end
                        end
                    S_011:
                        if (per_fin) begin
                            if (!on && int_pending) state <= S_IDLE;
                            else if (napnav) begin
                                int_wait <= !on || intreq2 || last;
                                if (on) intreq2 <= 1'b0;
                            end
                        end
                    default: state <= S_IDLE;
                endcase
                if (to_010) begin
                    state   <= S_010;
                    per_cnt <= per;
                    volume  <= vol;
                    buffer  <= dat;
                end
            end
        end
    end
endmodule
