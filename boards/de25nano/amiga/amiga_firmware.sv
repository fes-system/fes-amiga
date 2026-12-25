// SPDX-License-Identifier: GPL-3.0-or-later
// The Kickstart, and the CD32's extended ROM after it, on the way from the host into
// the SDRAM.
//
// The host sends a file as pairs of bytes, the first one in the low half. The
// Amiga is big-endian: the byte at an even address is the high half of a word.
// A pair that starts at an odd address takes two accesses.
module amiga_firmware
    import amiga_board_pkg::*;
(
    input  logic        clk, rst,
    // From the host. A pair is held until ready; enable[1] is its second byte.
    input  logic [19:0] firmware_addr,
    input  logic [15:0] firmware_data,
    input  logic [1:0]  firmware_enable,
    output logic        firmware_ready,
    // The SDRAM's I/O port.
    output logic        req,
    output logic [1:0]  be,
    output logic [24:0] addr,
    output logic [15:0] wdata,
    input  logic        ack
);
    logic second;                         // the second access of a split pair
    wire  odd   = firmware_addr[0];
    wire  split = odd && firmware_enable[1];
    always_ff @(posedge clk)
        if (rst) begin
            req <= 1'b0; be <= '0; addr <= '0; wdata <= '0; second <= 1'b0;
        end else if (req) begin
            if (ack) begin req <= 1'b0; second <= split && !second; end
        end else if (firmware_enable[0]) begin
            req   <= 1'b1;
            addr  <= ROM_BASE + 25'(firmware_addr[19:1]) + 25'(second);
            be    <= !odd ? {1'b1, firmware_enable[1]} : second ? 2'b10 : 2'b01;
            wdata <= odd ? firmware_data : {firmware_data[7:0], firmware_data[15:8]};
        end
    assign firmware_ready = req && ack && (!split || second);
endmodule
