// SPDX-License-Identifier: GPL-3.0-or-later
// Paula (8364): interrupts, audio, disk, serial port and pot inputs.
module paula
    import amiga_pkg::*;
(
    input  logic        clk, rst,
    input  logic [2:0]  phase,
    input  rga_t        rga,
    input  logic        rga_we, rga_dma,
    input  logic        cpu_read,          // the CPU is reading rga this slot
    input  logic [15:0] cdb,
    output logic [15:0] reg_dout,
    // DMA.
    input  logic        dmaen, input logic [4:0] dmacon_low,
    output logic        dmal,
    input  logic        dsk_take,          // Agnus stores the next word from the disk
    output logic [15:0] dsk_word,
    // Interrupts.
    input  logic        int_vertb, int_blit, line_start,
    input  logic        int2_n, int6_n,
    output logic [2:0]  ipl_n,
    // Disk, serial, pots.
    input  logic        dsk_rd_n, output logic dsk_wd, dsk_wg,
    input  logic        rxd, output logic txd,
    input  logic [3:0]  pot_btn_n,         // {right Y, right X, left Y, left X}
    input  logic [7:0]  pot_pos [4],
    input  logic [3:0]  pot_driven,        // the device drives the pin, which START can't discharge
    output logic [3:0]  pot_low,           // the pins that Paula itself pulls low
    // Audio: signed products of sample and volume, two channels a side.
    output logic signed [14:0] audio_l, audio_r
);
    wire cck_end = phase == 3'd7;
    logic [14:0] intena, adkcon;
    logic [13:0] intreq, int_set;

    // DMAL. Paula asks Agnus for its memory slots over one wire, with two bits for
    // each of them, in slots 2 to F of every line: three pairs for the disk, one for
    // each audio channel. The first bit is the direction of the disk DMA, or tells
    // that the channel starts its block again. The second is the request, and the
    // memory slot comes four slots after it. Both are settled as the pair begins.
    logic [4:0] dmal_slot;                  // stops at 16
    logic [1:0] dmal_out;
    logic [2:0] dsk_req;
    logic       dsk_write;
    logic [3:0] aud_req, aud_rst;
    wire  [7:0] dmal_first  = {1'b0, aud_rst, {3{dsk_write}}};
    wire  [7:0] dmal_second = {1'b0, aud_req & {4{dmaen}}, dsk_req};
    always_ff @(posedge clk)
        if (rst) begin dmal_slot <= 5'd16; dmal_out <= '0; end
        else if (line_start) dmal_slot <= '0;
        else if (cck_end) begin
            if (!dmal_slot[4]) dmal_slot <= dmal_slot + 5'd1;
            if (dmal_slot[0]) dmal_out <= {dmal_first[dmal_slot[3:1]], dmal_second[dmal_slot[3:1]]};
            else dmal_out <= {dmal_out[0], 1'b0};
        end
    assign dmal = dmal_out[1];

    // Audio channels. -------------------------------------------------------
    logic [3:0] aud_int, vol_we, per_we;
    logic [15:0] mdata [4];
    logic signed [7:0] smp [4];
    logic [6:0] vol [4];
    for (genvar i = 0; i < 4; i++) begin : ch
        localparam int P = (i + 3) % 4;
        paula_audio aud (.clk, .rst, .cck_end, .on(dmaen && dmacon_low[i]), .int_pending(intreq[7+i]),
            .reg_sel(rga[3:1]), .reg_we(rga_we && rga[8:4] == 5'(10 + i)), .cdb,
            .av(adkcon[i]), .ap(adkcon[4+i]),
            // Channel 0 has no modulator; channel 3 modulates nothing.
            .mod_vol_we(i != 0 && vol_we[P]), .mod_per_we(i != 0 && per_we[P]), .mod_data(mdata[P]),
            .out_vol_we(vol_we[i]), .out_per_we(per_we[i]), .out_data(mdata[i]),
            .dma_req(aud_req[i]), .dma_rst(aud_rst[i]), .dma_taken(cck_end && dmaen && dmal_slot == 5'(7 + 2 * i)),
            .int_req(aud_int[i]), .sample(smp[i]), .volume(vol[i]));
    end
    function automatic logic signed [13:0] scale(input logic signed [7:0] s, input logic [6:0] v);
        // Volumes of 64 and up are full scale.
        logic signed [7:0] g;
        logic signed [15:0] p;
        g = v[6] ? 8'sd64 : signed'({2'b00, v[5:0]});
        p = s * g;
        return p[13:0];
    endfunction
    always_ff @(posedge clk) begin
        audio_l <= 15'(scale(smp[0], vol[0])) + 15'(scale(smp[3], vol[3]));
        audio_r <= 15'(scale(smp[1], vol[1])) + 15'(scale(smp[2], vol[2]));
    end

    // Disk. -----------------------------------------------------------------
    logic [15:0] dskbytr;
    logic int_blk, int_syn;
    paula_disk disk (.clk, .rst, .ce7(phase[1:0] == 2'd3), .cck_end, .rga, .rga_we, .rga_dma,
        .byte_read(cpu_read && rga == R_DSKBYTR), .cdb, .dma_on(dmaen && dmacon_low[4]),
        .adkcon({1'b0, adkcon}), .dma_take(dsk_take), .dma_req(dsk_req), .dma_write(dsk_write),
        .dma_word(dsk_word), .dskbytr, .int_blk, .int_syn, .rd_pulse_n(dsk_rd_n),
        .wr_data(dsk_wd), .wr_gate(dsk_wg));

    // Serial port. The bit time is SERPER + 1 colour clocks. ------------------
    // A word goes out as a start bit and then everything up to its highest set
    // bit; what software calls the stop bit is just the last one. The next word
    // moves up when the shift register has been seen empty for a slot, and the
    // interrupt follows a slot later.
    logic [15:0] serper, tx_buf;
    logic [16:0] tx_sh;                 // bit 0 is on the line
    logic [9:0]  rx_sh, rx_buf;
    logic        tx_full, tx_busy, tx_moved, overrun, rx_busy;
    logic [14:0] tx_cnt, rx_cnt;
    logic [3:0]  rx_bits;
    logic [1:0]  rxd_s;
    logic        int_tbe, int_rbf;
    wire         serdat_we = rga_we && rga == R_SERDAT;
    assign       txd = !(tx_busy && !tx_sh[0]) && !adkcon[11];      // UARTBRK
    always_ff @(posedge clk) begin
        int_tbe <= 1'b0; int_rbf <= 1'b0;
        if (rst) begin
            {serper, tx_sh, tx_buf, rx_sh, rx_buf, tx_cnt, rx_cnt, rx_bits} <= '0;
            {tx_full, tx_busy, tx_moved, overrun, rx_busy} <= '0; rxd_s <= '1;
        end else begin
            rxd_s <= {rxd_s[0], rxd};
            if (rga_we && rga == R_SERPER) serper <= cdb;
            if (rga_we && rga == R_INTREQ && !cdb[15] && cdb[11]) overrun <= 1'b0;
            if (serdat_we) begin tx_buf <= cdb; tx_full <= 1'b1; end
            if (cck_end) begin
                tx_moved <= 1'b0; int_tbe <= tx_moved;
                if (tx_cnt != 0) tx_cnt <= tx_cnt - 15'd1;
                else if (tx_sh[16:1] != 0) begin
                    tx_sh <= tx_sh >> 1; tx_cnt <= serper[14:0];
                end else if (tx_busy) tx_busy <= 1'b0;
                else if (tx_full || serdat_we) begin
                    tx_sh <= {serdat_we ? cdb : tx_buf, 1'b0}; tx_cnt <= serper[14:0];
                    tx_busy <= 1'b1; tx_full <= 1'b0; tx_moved <= 1'b1;
                end
                // Receive: sample in the middle of each bit.
                if (!rx_busy) begin
                    if (!rxd_s[1]) begin rx_busy <= 1'b1; rx_cnt <= serper[14:0] >> 1; rx_bits <= '0; end
                end else if (rx_cnt != 0) rx_cnt <= rx_cnt - 15'd1;
                else begin
                    rx_cnt <= serper[14:0];
                    rx_sh  <= {rxd_s[1], rx_sh[9:1]};
                    rx_bits <= rx_bits + 4'd1;
                    if (rx_bits == 0 && rxd_s[1]) rx_busy <= 1'b0;
                    if (rx_bits == (serper[15] ? 4'd10 : 4'd9)) begin
                        rx_busy <= 1'b0; int_rbf <= 1'b1; overrun <= intreq[11];
                        rx_buf <= serper[15] ? {rxd_s[1], rx_sh[9:1]} : {rxd_s[1], rxd_s[1], rx_sh[9:2]};
                    end
                end
            end
        end
    end

    // Pot inputs. Each pin has a capacitor that Paula can discharge (START), drive
    // to a level, or leave to charge through whatever is plugged in. A counter
    // first counts the eight lines of the discharge, then starts again and counts
    // until its pin has gone high.
    //   pot_pos   lines that the charge takes, 0 to 254. 255 stands for a port
    //             without a paddle, where the pin never charges by itself.
    //   pot_btn_n a pressed button shorts the pin to ground
    logic [15:0] potgo;
    logic        pot_dis;                   // discharging
    logic [7:0]  pot [4];
    logic [3:0]  pot_high;                  // charge on each pin
    always_ff @(posedge clk)
        if (rst) begin
            potgo <= '0; pot_dis <= 1'b0; pot_high <= '0;
            for (int i = 0; i < 4; i++) pot[i] <= '0;
        end else begin
            for (int i = 0; i < 4; i++)
                if (!pot_btn_n[i])         pot_high[i] <= 1'b0;
                else if (potgo[9+2*i])     pot_high[i] <= potgo[8+2*i];
                else if (pot_driven[i])    pot_high[i] <= 1'b1;
                else if (pot_dis)          pot_high[i] <= 1'b0;
                else if (pot_pos[i] == 0 || (pot_pos[i] != 8'hFF && pot[i] >= pot_pos[i])) pot_high[i] <= 1'b1;
            if (line_start) begin
                for (int i = 0; i < 4; i++)
                    if (pot_dis)           pot[i] <= pot[i] == 8'd7 ? 8'd0 : pot[i] + 8'd1;
                    else if (!pot_high[i]) pot[i] <= pot[i] + 8'd1;
                if (pot[0] == 8'd7) pot_dis <= 1'b0;
            end
            if (rga_we && rga == R_POTGO) begin
                potgo <= cdb;
                if (cdb[0]) begin
                    pot_dis <= 1'b1;
                    for (int i = 0; i < 4; i++) pot[i] <= '0;
                end
            end
        end
    always_comb for (int i = 0; i < 4; i++) pot_low[i] = potgo[9+2*i] && !potgo[8+2*i];
    wire [15:0] potinp = {1'b0, pot_high[3], 1'b0, pot_high[2], 1'b0, pot_high[1], 1'b0, pot_high[0], 8'd0};

    // Interrupts. The two pins are sampled once per colour clock. ---------------
    logic int2, int6;
    always_ff @(posedge clk)
        if (rst) {int6, int2} <= '0;
        else if (cck_end) {int6, int2} <= ~{int6_n, int2_n};
    assign int_set = {int6, int_syn, int_rbf, aud_int, int_blit, int_vertb, 1'b0, int2, 1'b0, int_blk, int_tbe};
    always_ff @(posedge clk)
        if (rst) begin intena <= '0; intreq <= '0; adkcon <= '0; end
        else begin
            if (rga_we && rga == R_INTREQ)
                 intreq <= (cdb[15] ? intreq | cdb[13:0] : intreq & ~cdb[13:0]) | int_set;
            else intreq <= intreq | int_set;
            if (rga_we && rga == R_INTENA) intena <= cdb[15] ? intena | cdb[14:0] : intena & ~cdb[14:0];
            if (rga_we && rga == R_ADKCON) adkcon <= cdb[15] ? adkcon | cdb[14:0] : adkcon & ~cdb[14:0];
        end
    logic [2:0] level;
    wire [13:0] act = intreq & intena[13:0] & {14{intena[14]}};
    always_comb
        if      (act[13])    level = 3'd6;
        else if (|act[12:11]) level = 3'd5;
        else if (|act[10:7]) level = 3'd4;
        else if (|act[6:4])  level = 3'd3;
        else if (act[3])     level = 3'd2;
        else if (|act[2:0])  level = 3'd1;
        else                 level = 3'd0;
    always_ff @(posedge clk)
        if (rst) ipl_n <= 3'b111;
        else if (cck_end) ipl_n <= ~level;

    always_comb
        case (rga)
            R_ADKCONR: reg_dout = {1'b0, adkcon};
            R_POT0DAT: reg_dout = {pot[1], pot[0]};
            R_POT1DAT: reg_dout = {pot[3], pot[2]};
            R_POTINP:  reg_dout = potinp;
            R_SERDATR: reg_dout = {overrun, intreq[11], !tx_full, !tx_busy, rxd_s[1], 1'b0, rx_buf};
            R_DSKBYTR: reg_dout = dskbytr;
            R_INTENAR: reg_dout = {1'b0, intena};
            R_INTREQR: reg_dout = {2'b00, intreq};
            default:   reg_dout = '0;
        endcase
endmodule
