// SPDX-License-Identifier: GPL-3.0-or-later
`include "fes_computer.vh"
`include "fes_de25_ata_paged.vh"
// Moves the disks' data between the machine and the host's memory.
//
// Hard disk: the host serves single sectors (fes.fabric.de25-ata-paged). A page
// of the window holds a request {sector, write, number}, the host's answer
// {status, number} and one sector of data. A request that the machine has
// forgotten, because it was reset, is still seen through to its answer: the
// host may be busy with the shared sector.
//
// Floppies: the image lies in the window, and the drives read and write its
// words in place. Checking a new image is a CRC-32 over it, about 0.1 s
// for an ADF and 0.3 s for raw tracks, in between everything else.
module amiga_disk_link
    import amiga_board_pkg::*;
(
    input  logic         clk, rst,
    // amiga_disks: units 0, 1 and 2.
    input  logic [2:0]   verify,
    input  logic [31:0]  crc [2],
    input  logic [1:0]   raw,
    output logic [2:0]   verify_done,
    output logic         verify_ok,        // a floppy's; the hard disk needs no check
    output logic         hard_busy, hard_written,
    // ata_drive.
    input  logic         disk_req, disk_we,
    input  logic [27:0]  disk_lba,
    output logic         disk_done, disk_error,
    output logic [7:0]   buf_addr,
    output logic         buf_we,
    output logic [15:0]  buf_wdata,
    input  logic [15:0]  buf_rdata,
    // The floppy drives, in words, held until ack.
    input  logic [1:0]   drive_req, drive_we,
    input  logic [20:0]  drive_addr [2],
    input  logic [15:0]  drive_wdata [2],
    output logic [1:0]   drive_ack,
    output logic [15:0]  drive_rdata,
    // The window: one access of 16 bytes, held until done, which lasts one clock.
    // rdata is valid with it. The first byte is the lowest.
    output logic         req, we,
    output logic [27:4]  addr,
    output logic [15:0]  be,
    output logic [127:0] wdata,
    input  logic         done,
    input  logic [127:0] rdata
);
    localparam logic [27:4] CONTROL = 24'(`FES_DE25_ATA_PAGED_WINDOW_OFFSET >> 4),
                            SECTOR  = CONTROL + 24'(`FES_DE25_ATA_PAGED_DATA_OFFSET >> 4);
    localparam logic [17:0] ADF_LAST    = {ADF_SECTORS, 5'd0} - 18'd1,
                            TRACKS_LAST = {TRACKS_SECTORS, 5'd0} - 18'd1;
    localparam logic [6:0]  POLL = 7'd127;                   // 4.5 us from answer to question

    // The Amiga's words have their first byte on top.
    function automatic logic [15:0] swap(input logic [15:0] v);
        return {v[7:0], v[15:8]};
    endfunction

    // Who has the window. Each asks with a level and gets done. -----------------------
    typedef enum logic [1:0] {DF0, DF1, HARD, CHECK} owner_t;
    owner_t      owner;
    logic        given;                                      // the owner still wants its answer
    logic        hard_req, hard_we, check_req;
    logic [27:4] hard_addr, check_addr;
    logic [15:0] hard_be;
    logic [127:0] hard_wdata;
    wire         hard_done  = done && owner == HARD;
    wire         check_done = done && owner == CHECK;
    logic [2:0]  lane;
    assign drive_ack   = {done && given && owner == DF1, done && given && owner == DF0};
    assign drive_rdata = swap(rdata[16 * lane +: 16]);
    always_ff @(posedge clk)
        if (rst) begin
            {req, we, addr, be, wdata, given, lane} <= '0; owner <= DF0;
        end else if (req) begin
            if (done) req <= 1'b0;
            if (!owner[1] && !drive_req[owner[0]]) given <= 1'b0;
        end else if (|drive_req) begin
            // Not to be asked again in the clock after its answer: req is still low
            // then, and so is the drive's.
            automatic logic d = !drive_req[0];
            req <= 1'b1; given <= 1'b1; owner <= d ? DF1 : DF0;
            we <= drive_we[d]; lane <= drive_addr[d][2:0];
            addr <= FLOPPY_BASE[27:4] + (d ? FLOPPY_STRIDE[27:4] : '0) + 24'(drive_addr[d][20:3]);
            be <= 16'd3 << {drive_addr[d][2:0], 1'b0}; wdata <= {8{swap(drive_wdata[d])}};
        end else if (hard_req) begin
            req <= 1'b1; owner <= HARD;
            we <= hard_we; addr <= hard_addr; be <= hard_be; wdata <= hard_wdata;
        end else if (check_req) begin
            req <= 1'b1; owner <= CHECK;
            we <= 1'b0; addr <= check_addr; be <= '1;
        end

    // Hard disk. ------------------------------------------------------------------------
    enum logic [3:0] {IDLE, FORGET, FORGOTTEN, FILL, STORE, SETTLE, ASK, WAIT, LOOK, LOAD, PUT, ANSWER} state;
    logic [31:0]  number;                                    // of the request; 0 is none
    logic [27:0]  lba;
    logic         write, wanted, failed;
    logic [4:0]   beat;
    logic [3:0]   n;                                         // words within the beat
    logic [6:0]   pause;
    logic [127:0] data;
    assign hard_req   = state inside {FORGET, FORGOTTEN, STORE, SETTLE, ASK, LOOK, LOAD};
    assign hard_we    = state inside {FORGET, STORE, ASK};
    assign hard_addr  = state inside {STORE, SETTLE, LOAD} ? SECTOR + 24'(beat) : CONTROL;
    assign hard_be    = state == STORE ? 16'hFFFF : 16'h00FF;
    assign hard_wdata = state == STORE ? data : state == ASK ? {64'd0, lba, 3'd0, write, number} : 128'd0;
    assign buf_addr   = {beat, n[2:0]};
    assign buf_we     = state == PUT && wanted;
    assign buf_wdata  = swap(data[15:0]);
    assign disk_done  = state == ANSWER && wanted;
    assign disk_error = failed;
    assign hard_busy    = write && state inside {STORE, SETTLE, ASK, WAIT, LOOK, ANSWER};
    assign hard_written = write && state == ANSWER && !failed;
    assign verify_done[0] = state == FORGOTTEN && hard_done && verify[0];
    always_ff @(posedge clk)
        if (rst) begin
            state <= IDLE; {number, lba, write, wanted, failed, beat, n, pause, data} <= '0;
        end else begin
            if (!disk_req) wanted <= 1'b0;
            case (state)
                // A new disk: the host's count starts again.
                IDLE: begin
                    {beat, n, failed} <= '0;
                    if (verify[0]) state <= FORGET;
                    else if (disk_req) begin
                        wanted <= 1'b1; write <= disk_we; lba <= disk_lba;
                        number <= number == '1 ? 32'd1 : number + 32'd1;
                        state <= disk_we ? FILL : ASK;
                    end
                end
                FORGET:    if (hard_done) begin number <= '0; state <= FORGOTTEN; end
                FORGOTTEN: if (hard_done) state <= IDLE;
                // A sector to the host: words arrive a clock after their address.
                FILL: if (!wanted) state <= IDLE;
                    else begin
                        n <= n + 4'd1;
                        if (n != 0) data <= {swap(buf_rdata), data[127:16]};
                        if (n == 4'd8) begin n <= '0; state <= STORE; end
                    end
                STORE: if (hard_done) begin
                    if (beat == '1) state <= SETTLE;
                    else begin beat <= beat + 5'd1; state <= FILL; end
                end
                // The last of it read back is in memory, and all before it.
                SETTLE: if (hard_done) state <= ASK;
                ASK: if (hard_done) begin pause <= POLL; beat <= '0; state <= WAIT; end
                WAIT: if (verify[0]) state <= FORGET;
                    else if (pause == 0) state <= LOOK;
                    else pause <= pause - 7'd1;
                LOOK: if (hard_done) begin
                    failed <= rdata[103:96] != 8'(`FES_DE25_ATA_PAGED_STATUS_OK);
                    pause <= POLL;
                    if (rdata[95:64] != number) state <= WAIT;
                    else if (write || rdata[103:96] != 8'(`FES_DE25_ATA_PAGED_STATUS_OK)) state <= ANSWER;
                    else state <= LOAD;
                end
                // A sector from the host.
                LOAD: if (hard_done) begin data <= rdata; state <= PUT; end
                PUT: begin
                    data <= data >> 16;
                    n <= n + 4'd1;
                    if (n == 4'd7) begin
                        n <= '0; beat <= beat + 5'd1;
                        state <= beat == '1 ? ANSWER : LOAD;
                    end
                end
                default: state <= IDLE;                      // ANSWER
            endcase
        end

    // A floppy's image against its CRC-32, 16 bits a clock. -------------------------------
    function automatic logic [31:0] crc32(input logic [31:0] sum, input logic [15:0] v);
        crc32 = sum ^ {16'd0, v};
        for (int i = 0; i < 16; i++) crc32 = crc32 >> 1 ^ (crc32[0] ? `FES_COMPUTER_MEDIA_CRC32_POLYNOMIAL : 32'd0);
    endfunction
    enum logic [1:0] {REST, READ, SUM, JUDGE} check;
    logic         checked;                                   // drive
    logic [17:0]  at;
    logic [2:0]   k;
    logic [127:0] image;
    logic [31:0]  sum;
    assign check_req  = check == READ;
    assign check_addr = FLOPPY_BASE[27:4] + (checked ? FLOPPY_STRIDE[27:4] : '0) + 24'(at);
    assign verify_ok  = sum == ~crc[checked];
    assign verify_done[2:1] = {check == JUDGE && checked, check == JUDGE && !checked};
    always_ff @(posedge clk)
        if (rst) begin check <= REST; {checked, at, k, image, sum} <= '0; end
        else
            case (check)
                REST: begin
                    at <= '0; k <= '0; sum <= '1; checked <= !verify[1];
                    if (|verify[2:1]) check <= READ;
                end
                READ: if (check_done) begin
                    image <= rdata;
                    check <= verify[{checked, !checked}] ? SUM : REST;
                end
                SUM: begin
                    sum <= crc32(sum, image[15:0]); image <= image >> 16;
                    k <= k + 3'd1;
                    if (k == '1) begin
                        at <= at + 18'd1;
                        check <= at == (raw[checked] ? TRACKS_LAST : ADF_LAST) ? JUDGE : READ;
                    end
                end
                JUDGE: check <= REST;
            endcase
endmodule
