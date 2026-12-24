// SPDX-License-Identifier: GPL-3.0-or-later
// What shares the SDRAM's second slot with the ROM: the firmware and the disk
// image on their way in, the disk image on its way back to the host, and the
// floppy drive. One access at a time; the drive goes first, because the disk
// doesn't stop turning.
//
// The host sends a file as pairs of bytes, the first one in the low half. The
// Amiga is big-endian: the byte at an even address is the high half of a word.
// A pair that starts at an odd address takes two accesses.
module amiga_store
    import amiga_board_pkg::*;
(
    input  logic        clk, rst,
    // From the host. A pair is held until ready; enable[1] is its second byte.
    input  logic [17:0] firmware_addr,
    input  logic [15:0] firmware_data,
    input  logic [1:0]  firmware_enable,
    output logic        firmware_ready,
    input  logic [19:0] media_addr,
    input  logic [15:0] media_data,
    input  logic [1:0]  media_enable,
    output logic        media_ready,
    // Back to the host, one byte at a time, held until ready.
    input  logic        copy_req,
    input  logic [19:0] copy_addr,
    output logic        copy_ready,
    output logic [7:0]  copy_data,
    // DF0, in words, held until ack.
    input  logic        drive_req, drive_we,
    input  logic [18:0] drive_addr,
    input  logic [15:0] drive_wdata,
    output logic        drive_ack,
    output logic [15:0] drive_rdata,
    // The SDRAM's I/O port.
    output logic        req, we,
    output logic [1:0]  be,
    output logic [24:0] addr,
    output logic [15:0] wdata,
    input  logic        ack,
    input  logic [15:0] rdata
);
    typedef enum logic [1:0] {DRIVE, FIRMWARE, MEDIA, COPY} source_t;
    source_t source;
    logic    split, second;           // two accesses; this is the second

    task automatic store(input logic [24:0] base, input logic [19:0] at, input logic [15:0] data,
                         input logic both);
        we    <= 1'b1;
        split <= at[0] && both;
        addr  <= base + {6'd0, at[19:1]} + 25'(second);
        be    <= !at[0] ? {1'b1, both} : second ? 2'b10 : 2'b01;
        wdata <= at[0] ? data : {data[7:0], data[15:8]};
    endtask

    always_ff @(posedge clk)
        if (rst) begin
            req <= 1'b0; we <= 1'b0; be <= '0; addr <= '0; wdata <= '0;
            source <= DRIVE; split <= 1'b0; second <= 1'b0;
        end else if (req) begin
            if (ack) begin req <= 1'b0; second <= split && !second; end
        end else begin
            split <= 1'b0;
            // The second half of a pair stays with its source.
            if (drive_req && !second) begin
                req <= 1'b1; source <= DRIVE;
                we <= drive_we; be <= 2'b11; addr <= DISK_BASE + {6'd0, drive_addr}; wdata <= drive_wdata;
            end else if (firmware_enable[0]) begin
                req <= 1'b1; source <= FIRMWARE;
                store(ROM_BASE, {2'b00, firmware_addr}, firmware_data, firmware_enable[1]);
            end else if (media_enable[0]) begin
                req <= 1'b1; source <= MEDIA;
                store(DISK_BASE, media_addr, media_data, media_enable[1]);
            end else if (copy_req) begin
                req <= 1'b1; source <= COPY;
                we <= 1'b0; be <= 2'b11; addr <= DISK_BASE + {6'd0, copy_addr[19:1]};
            end
        end

    wire done = req && ack && (!split || second);
    assign drive_ack      = done && source == DRIVE;
    assign firmware_ready = done && source == FIRMWARE;
    assign media_ready    = done && source == MEDIA;
    assign copy_ready     = done && source == COPY;
    assign drive_rdata    = rdata;
    assign copy_data      = copy_addr[0] ? rdata[7:0] : rdata[15:8];
endmodule
