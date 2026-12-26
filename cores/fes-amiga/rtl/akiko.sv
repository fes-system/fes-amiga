// SPDX-License-Identifier: GPL-3.0-or-later
// Akiko, the CD32's own chip: the CD drive's port with its DMA, the lines of the
// save memory, and the chunky-to-planar converter. Commodore published where it
// sits (B80000-B87FFF, 32 bits, no wait states) but not its registers. What is here
// was read off the drivers in the CD32's ROM; docs/cd32.md says what they show and
// what is a guess.
//
//   00  identification: C0CACAFE
//   04  interrupts, 08 which of them reach the processor (INT2)
//         31 subcode of a sector is there      cleared by writing 18
//         30 28 takes a byte for the drive     without DMA
//         29 a byte from the drive is at 28    without DMA; reading 28 takes it
//         28 receive index reached 1F          cleared by writing 1F
//         27 transmit index is at 1D
//         26 a sector is in memory             cleared by writing 20
//   10  sectors: 16 slots of 4 KiB, aligned to 64 KiB
//   14  1 KiB: +000 bytes from the drive, +100 subcode, +200 bytes to the drive
//   18  byte: bit 7 is the half of the subcode buffer that was filled last
//   19  byte: transmit index       1D  byte: where transmitting ends
//   1A  byte: receive index        1F  byte: receive index that interrupts
//   20  word: slots that may be filled; writing sets bits
//   24  switches: 31 subcode, 26 sectors, any of 30, 29 and 27 DMA for the drive's bytes
//   28  byte: to and from the drive, without DMA
//   30  I2C: 31 clock, 30 data, 15 and 14 drive them
//   38  chunky to planar: eight longs in, eight planes out
module akiko (
    input  logic        clk, rst,         // rst: the machine's, or the RESET instruction
    // The CPU's bus: sel is a decoded cycle, and lasts until its end.
    input  logic        sel, rw,
    input  logic [5:2]  addr,
    input  logic [3:0]  be,               // bit 3 is the byte with the lowest address
    input  logic [31:0] wdata,
    output logic [31:0] rdata,
    output logic        int2_n,

    // Chip memory, in longs: req holds until ack, which lasts one clock and has the
    // data of a read.
    output logic        dma_req, dma_we,
    output logic [20:2] dma_addr,
    output logic [31:0] dma_wdata,
    output logic [3:0]  dma_be,
    input  logic        dma_ack,
    input  logic [31:0] dma_rdata,

    // The drive (cd32_drive.sv). A byte or a long moves in a clock with valid and ready.
    output logic        tx_valid,
    output logic [7:0]  tx_data,
    input  logic        tx_ready,
    input  logic        rx_valid,
    input  logic [7:0]  rx_data,
    output logic        rx_ready,
    output logic        sec_open,         // there is a slot for a sector
    input  logic        sec_valid,
    input  logic [31:0] sec_data,         // 588 longs from the sync bytes on
    output logic        sec_ready,
    input  logic        sec_idle,         // the drive is not within a sector
    input  logic        sub_valid,        // one clock: a sector went by

    // The save memory's lines: 0 pulls low.
    output logic        scl_o, sda_o,
    input  logic        sda_i
);
    localparam logic [9:0] LAST_LONG = 10'd587;

    // The processor's side. Write data is there two clocks into a cycle. A read that
    // moves something on does it when the cycle is over.
    logic [1:0] on;
    logic       written, read_plane, read_byte;
    always_ff @(posedge clk)
        if (rst || !sel) {on, written} <= '0;
        else begin on <= {on[0], 1'b1}; written <= on[1]; end
    wire        wr = sel && !rw && on[1] && !written;
    wire [5:0]  at = {addr, 2'b00};
    function automatic logic [31:0] merge(input logic [31:0] old, input logic [31:0] new_, input logic [3:0] en);
        for (int i = 0; i < 4; i++) merge[8*i +: 8] = en[i] ? new_[8*i +: 8] : old[8*i +: 8];
    endfunction

    logic [31:0] inten, control, i2c;
    logic [20:16] sectors;
    logic [20:10] buffers;
    logic [15:0] slots;
    logic [7:0]  tx_index, tx_end, rx_index, rx_stop;
    logic        sub_half, int_sub, int_rx, int_sec;
    wire         talk   = |{control[30:29], control[27]};       // by DMA
    assign int2_n = !(|(intreq & inten));

    // DMA: whoever comes first in this list goes first.
    enum logic [2:0] {NOBODY, SECTOR, COUNTER, SUBCODE, RECEIVE, TRANSMIT} who;
    logic        sub_busy, tx_have, tx_by_hand;
    logic [12:0] tx_wait;                 // until the next byte is fetched
    logic [4:0]  sub_at, count;           // count: sectors since the switch was set
    logic [9:0]  sec_at;
    logic        sec_live, sec_put, sec_end;  // live: this sector goes to memory
    logic [31:0] sec_hold;
    logic [7:0]  rx_hold;
    logic        rx_have;
    wire  [31:0] intreq = {int_sub, !talk && !tx_have && tx_wait == 0, !talk && rx_have, int_rx, tx_index == tx_end, int_sec, 26'd0};
    wire  [3:0]  slot = count[3:0];
    wire         sec_on = control[26];
    assign sec_open  = sec_on && slots[slot] && !sec_end && sec_at == 0;
    // With the switch off, what is left of a sector goes nowhere.
    assign sec_ready = !sec_put && !sec_end;
    assign rx_ready  = !rx_have;
    assign tx_valid  = tx_have;

    always_ff @(posedge clk)
        if (rst) begin
            {inten, control, i2c, sectors, buffers, slots, tx_index, tx_end, rx_index, rx_stop} <= '0;
            {sub_half, int_sub, int_rx, int_sec, sub_busy, sub_at, count, sec_at, sec_live, sec_put, sec_end, sec_hold} <= '0;
            {rx_hold, rx_have, tx_have, tx_by_hand, tx_wait, tx_data, read_byte, dma_req, dma_we, dma_addr, dma_wdata, dma_be} <= '0;
            who <= NOBODY;
        end else begin
            if (tx_valid && tx_ready) begin tx_have <= 1'b0; if (!tx_by_hand) tx_index <= tx_index + 8'd1; end
            // Bytes go out in a serial line's time. The first one waits longer: CD32Load's
            // driver sets 1D before it has written the command (docs/cd32.md).
            if (talk && tx_index == tx_end) tx_wait <= '1;
            else if (!tx_have && tx_wait != 0) tx_wait <= tx_wait - 13'd1;
            read_byte <= sel && rw && at == 6'h28 && be[3];
            if (read_byte && !sel && !talk) rx_have <= 1'b0;
            if (rx_valid && rx_ready) begin rx_have <= 1'b1; rx_hold <= rx_data; end
            if (sec_valid && sec_ready) begin
                sec_hold <= sec_data;
                sec_at   <= sec_at == LAST_LONG ? 10'd0 : sec_at + 10'd1;
                if (sec_at == 0) sec_live <= sec_on;    // the counter goes there, at the end
                else if (sec_live) begin
                    sec_put <= 1'b1;
                    sec_end <= sec_at == LAST_LONG;
                end
            end
            // A command or an open lid ended the sector early. The next one starts afresh.
            if (sec_idle && !sec_end) {sec_at, sec_live, sec_put} <= '0;
            if (sub_valid && control[31] && !sub_busy) begin sub_busy <= 1'b1; sub_at <= '0; end

            if (dma_req) begin
                if (dma_ack) begin
                    dma_req <= 1'b0; who <= NOBODY;
                    case (who)
                        SECTOR:   sec_put <= 1'b0;
                        COUNTER:  begin
                            sec_end <= 1'b0; int_sec <= 1'b1; slots[slot] <= 1'b0; count <= count + 5'd1;
                        end
                        SUBCODE:  begin
                            sub_at <= sub_at + 5'd1;
                            if (sub_at == 5'd23) begin sub_busy <= 1'b0; int_sub <= 1'b1; sub_half <= !sub_half; end
                        end
                        RECEIVE:  begin
                            rx_have <= 1'b0; rx_index <= rx_index + 8'd1;
                            if (rx_index + 8'd1 == rx_stop) int_rx <= 1'b1;
                        end
                        TRANSMIT: begin
                            tx_have <= 1'b1; tx_by_hand <= 1'b0; tx_wait <= 13'd4095;
                            tx_data <= dma_rdata[{~tx_index[1:0], 3'd0} +: 8];
                        end
                        default: ;
                    endcase
                end
            end else begin
                dma_req <= 1'b1; dma_we <= 1'b1; dma_be <= 4'hF;
                if (sec_put) begin
                    // sec_at has moved on already.
                    who <= SECTOR; dma_addr <= {sectors, slot, sec_end ? LAST_LONG : sec_at - 10'd1}; dma_wdata <= sec_hold;
                end else if (sec_end) begin
                    who <= COUNTER; dma_addr <= {sectors, slot, 10'd0}; dma_wdata <= {27'd0, count};
                end else if (sub_busy) begin
                    // R to W are only on CD+G discs, and no image has them.
                    who <= SUBCODE; dma_addr <= {buffers, 2'b01, !sub_half, sub_at}; dma_wdata <= '0;
                end else if (talk && rx_have) begin
                    who <= RECEIVE; dma_addr <= {buffers, 2'b00, rx_index[7:2]}; dma_wdata <= {4{rx_hold}};
                    dma_be <= 4'b1000 >> rx_index[1:0];
                end else if (talk && !tx_have && tx_index != tx_end && tx_wait == 0) begin
                    who <= TRANSMIT; dma_we <= 1'b0; dma_addr <= {buffers, 2'b10, tx_index[7:2]};
                end else dma_req <= 1'b0;
            end

            if (wr)
                case (at)
                    6'h08: inten <= merge(inten, wdata, be);
                    6'h10: if (be[2]) sectors <= wdata[20:16];
                    6'h14: begin
                        if (be[2]) buffers[20:16] <= wdata[20:16];
                        if (be[1]) buffers[15:10] <= wdata[15:10];
                    end
                    6'h18: if (be[3]) int_sub <= 1'b0;
                    6'h1C: begin
                        if (be[2]) tx_end <= wdata[23:16];
                        if (be[0]) begin rx_stop <= wdata[7:0]; int_rx <= 1'b0; end
                    end
                    6'h20: if (|be[3:2]) begin
                        for (int i = 0; i < 16; i++) if (be[2 + i / 8] && wdata[16 + i]) slots[i] <= 1'b1;
                        int_sec <= 1'b0;
                    end
                    6'h24: begin
                        control <= merge(control, wdata, be);
                        if (be[3] && wdata[26] && !control[26]) count <= '0;
                        if (!talk) tx_wait <= '1;
                    end
                    6'h28: if (be[3] && intreq[30]) begin
                        tx_have <= 1'b1; tx_by_hand <= 1'b1; tx_data <= wdata[31:24]; tx_wait <= 13'd4095;
                    end
                    6'h30: i2c <= merge(i2c, wdata, be);
                    default: ;
                endcase
            if (!sec_on) {sec_live, sec_put, sec_end, int_sec} <= '0;
        end

    assign scl_o = !i2c[15] || i2c[31];
    assign sda_o = !i2c[14] || i2c[30];

    // Chunky to planar. The first pixel is the byte with the lowest address, and the
    // leftmost, which is the top bit of a plane.
    logic [31:0] chunky [8];
    logic [2:0]  put, get;
    logic [31:0] plane;
    always_comb for (int i = 0; i < 32; i++) plane[31 - i] = chunky[i / 4][8 * (3 - i % 4) + int'(get)];
    always_ff @(posedge clk)
        if (rst) begin
            put <= '0; get <= '0; read_plane <= 1'b0;
            for (int i = 0; i < 8; i++) chunky[i] <= '0;
        end else begin
            read_plane <= sel && rw && at == 6'h38 && be[0];
            if (wr && at == 6'h38) begin
                chunky[put] <= merge(chunky[put], wdata, be);
                if (be[0]) put <= put + 3'd1;
                get <= '0;
            end else if (read_plane && !sel) begin get <= get + 3'd1; put <= '0; end
        end

    always_comb
        case (at)
            6'h00:   rdata = 32'hC0CA_CAFE;
            6'h04:   rdata = intreq;
            6'h08:   rdata = inten;
            6'h10:   rdata = {11'd0, sectors, 16'd0};
            6'h14:   rdata = {11'd0, buffers, 10'd0};
            6'h18:   rdata = {sub_half, 7'd0, tx_index, rx_index, 8'd0};
            6'h1C:   rdata = {8'd0, tx_end, 8'd0, rx_stop};
            6'h20:   rdata = {slots, 16'd0};
            6'h24:   rdata = control;
            6'h28:   rdata = {rx_hold, 24'd0};
            6'h30:   rdata = {scl_o, sda_o && sda_i, 14'd0, i2c[15:14], 14'd0};
            6'h38:   rdata = plane;
            default: rdata = '0;
        endcase
endmodule
