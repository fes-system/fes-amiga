// SPDX-License-Identifier: GPL-3.0-or-later
// One Paula audio channel: the published five-state machine (Hardware
// Reference Manual, figure 5-8). The states keep the manual's binary names.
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
    logic [15:0] len, len_cnt, per, per_cnt, dat, buffer;
    logic [6:0]  vol;
    logic        intreq2;

    wire dat_we  = reg_we && reg_sel == 3'd5;
    wire len_fin = len_cnt == 16'd1;
    wire per_fin = per_cnt == 16'd1;
    wire napnav  = av || !ap;
    assign out_data = dat;
    assign sample   = (av || ap || state[1] == 1'b0) ? 8'sd0 : signed'(state == S_010 ? buffer[15:8] : buffer[7:0]);

    // to_010: load the output buffer and start the high byte.
    logic to_010, to_011;
    assign to_010 = cck_end && ((state == S_IDLE && !on && dat_we && !int_pending) ||
                                (state == S_101 && on && dat_we) ||
                                (state == S_011 && per_fin && (on || !int_pending)));
    assign to_011 = cck_end && state == S_010 && per_fin;
    assign out_vol_we = to_010 && av;
    assign out_per_we = (to_011 && ap) || (to_010 && ap && !av);

    always_ff @(posedge clk) begin
        int_req <= 1'b0;
        if (rst) begin
            state <= S_IDLE; {len, len_cnt, per, per_cnt, dat, buffer} <= '0;
            {vol, volume} <= '0; {intreq2, dma_req, dma_rst} <= '0;
        end else begin
            if (dma_taken) {dma_req, dma_rst} <= '0;
            if (cck_end) begin
                if (state[1]) per_cnt <= per_cnt - 16'd1;
                if (reg_we)
                    case (reg_sel)
                        3'd2: len <= cdb;
                        3'd3: per <= cdb;
                        3'd4: vol <= cdb[6:0];
                        3'd5: dat <= cdb;
                        default: ;
                    endcase
                if (mod_vol_we) vol <= mod_data[6:0];
                if (mod_per_we) per <= mod_data;

                // Word counting while DMA feeds the channel.
                if (dat_we && on && state != S_IDLE) begin
                    if (!len_fin) len_cnt <= len_cnt - 16'd1;
                    else begin
                        len_cnt <= len; dma_rst <= 1'b1;
                        if (state != S_001) intreq2 <= 1'b1;
                    end
                end

                case (state)
                    S_IDLE:
                        if (on) begin
                            state <= S_001; len_cnt <= len; intreq2 <= 1'b0;
                            dma_req <= 1'b1; dma_rst <= 1'b1;
                        end else if (to_010) int_req <= 1'b1;
                    S_001:
                        if (!on) state <= S_IDLE;
                        else if (dat_we) begin state <= S_101; int_req <= 1'b1; dma_req <= 1'b1; end
                    S_101:
                        if (!on) state <= S_IDLE;
                        else if (dat_we && napnav) dma_req <= 1'b1;
                    S_010:
                        if (per_fin) begin
                            state <= S_011; per_cnt <= per;
                            if (ap) begin
                                if (on) dma_req <= 1'b1;
                                if (on ? intreq2 : 1'b1) int_req <= 1'b1;
                                intreq2 <= 1'b0;
                            end
                        end
                    S_011:
                        if (per_fin) begin
                            if (!on && int_pending) state <= S_IDLE;
                            else if (napnav) begin
                                if (on) dma_req <= 1'b1;
                                if (on ? intreq2 : 1'b1) int_req <= 1'b1;
                                intreq2 <= 1'b0;
                            end
                        end
                    default: state <= S_IDLE;
                endcase
                if (to_010) begin
                    state   <= S_010;
                    per_cnt <= per;
                    volume  <= vol;
                    // The manual start plays the word being written.
                    buffer  <= dat_we ? cdb : dat;
                end
            end
        end
    end
endmodule
