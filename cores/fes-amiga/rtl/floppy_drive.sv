// SPDX-License-Identifier: GPL-3.0-or-later
// A 3.5" double-density drive. Behind it is an ADF image (80 cylinders, 2 sides,
// 11 sectors of 512 bytes), or one of raw tracks, which floppy_tracks reads and
// nobody writes. The rest of this file is about the ADF.
//
// Reading encodes the AmigaDOS track format as the disk turns. Writing decodes
// the sectors Paula writes and stores them back in the image. A revolution is
// 6334 words of seven-colour-clock bit cells, 200 ms.
//
// Sector layout, in 16-bit MFM words:
//   0-1 zeros   2-3 sync 4489   4-7 info   8-23 label   24-27 header checksum
//   28-31 data checksum   32-287 odd data bits   288-543 even data bits
module floppy_drive #(
    parameter bit EXTERNAL = 1'b0        // external drives answer the ID scan
) (
    input  logic        clk, rst,
    input  logic        cck_end,
    // Drive connector. A drive that isn't connected answers nothing.
    input  logic        connected,
    input  logic        sel_n, mtr_n, step_n, dir, side_n,
    output logic        chng_n, wpro_n, tk0_n, rdy_n, index_n,
    output logic        rd_n,            // flux transitions
    input  logic        wr_pulse, wr_gate,
    output logic        led,
    // Image: word addresses within it. One request at a time; ack ends it.
    input  logic        disk_in, write_protect,
    input  logic        raw,             // the image holds raw tracks
    output logic        mem_req, mem_we,
    output logic [20:0] mem_addr,
    output logic [15:0] mem_wdata,
    input  logic        mem_ack,
    input  logic [15:0] mem_rdata,
    output logic        writing           // a track is on its way in
);
    localparam logic [12:0] TRACK_WORDS = 13'd6334, SECTOR_WORDS = 13'd544;
    localparam logic [20:0] SPIN_UP = 21'd1773447;     // 500 ms in colour clocks
    // Step pulses that follow each other faster than this (40 us) don't move the
    // head. An assumption: drives differ, and none is specified below 3 ms.
    localparam logic [7:0]  STEP_GAP = 8'd138;

    // Mechanics. ---------------------------------------------------------------
    logic        sel_q, step_q, motor, changed;
    logic [6:0]  cyl;
    logic [20:0] spin;
    logic [7:0]  step_gap;
    wire         ready = motor && spin == SPIN_UP;
    wire         sel   = !sel_n && connected;
    wire         side  = !side_n;
    always_ff @(posedge clk)
        if (rst) begin
            sel_q <= 1'b1; step_q <= 1'b1; motor <= 1'b0; changed <= 1'b1; cyl <= '0; spin <= '0;
            step_gap <= '0;
        end else begin
            sel_q <= sel_n; step_q <= step_n;
            // The motor line is latched when the drive is selected.
            if (sel_q && !sel_n) motor <= !mtr_n && connected;
            if (!motor) spin <= '0;
            else if (cck_end && spin != SPIN_UP) spin <= spin + 21'd1;
            if (cck_end && step_gap != 0) step_gap <= step_gap - 8'd1;
            if (sel && !step_q && step_n && step_gap == 0) begin
                step_gap <= STEP_GAP;
                if (!dir) begin if (cyl != 7'd82) cyl <= cyl + 7'd1; end
                else if (cyl != 0) cyl <= cyl - 7'd1;
                changed <= 1'b0;
            end
            if (!disk_in) changed <= 1'b1;
        end
    assign led     = motor;
    assign chng_n  = !(sel && changed);
    assign wpro_n  = !(sel && (write_protect || raw || !disk_in));
    assign tk0_n   = !(sel && cyl == 0);
    assign rdy_n   = !(sel && ((ready && disk_in) || (EXTERNAL && !motor)));

    // Rotation. ----------------------------------------------------------------
    logic [5:0]  cell_cnt;
    logic [3:0]  bit_n;
    logic [12:0] word_n;                   // within the track
    logic [9:0]  off;                      // within the sector
    logic [3:0]  sector;                   // 11: the gap
    logic [15:0] sh;
    wire turning  = motor && disk_in;
    wire cell_end = cell_cnt == 6'd55;
    wire word_end = cell_end && bit_n == 4'd15;
    wire in_gap   = sector == 4'd11;
    // Sector buffer: the decoded sector for reads, the odd bits for writes.
    logic [15:0] buffer [256];
    logic [15:0] buf_q, buf_d;
    logic [7:0]  buf_ra, buf_wa;
    logic        buf_we;
    logic [7:0]  widx;                     // word of the sector being written
    always_ff @(posedge clk) begin
        if (buf_we) buffer[buf_wa] <= buf_d;
        buf_q <= buffer[buf_ra];
    end

    // Sector start in words: (cylinder * 2 + side) * 11 sectors of 256 words.
    wire [7:0]  track = {cyl, side};
    wire [10:0] track_base = {track, 3'b000} + {2'b00, track, 1'b0} + {3'b000, track};
    function automatic logic [15:0] mfm(input logic [15:0] d, input logic prior);
        logic [15:0] r;
        r = d & 16'h5555;
        for (int i = 15; i > 0; i -= 2) r[i] = !(r[i-1] || (i == 15 ? prior : r[(i + 1) & 15]));
        return r;
    endfunction

    // The two images' ways to the head. -------------------------------------------
    logic        raw_index, raw_pulse, raw_req, adf_req, adf_we;
    logic [20:0] raw_addr;
    logic [18:0] adf_addr;
    floppy_tracks tracks (.clk, .rst, .turning(turning && raw), .track, .pulse(raw_pulse), .index(raw_index),
        .mem_req(raw_req), .mem_addr(raw_addr), .mem_ack(mem_ack && raw_req), .mem_rdata);
    assign mem_req  = adf_req || raw_req;
    assign mem_we   = adf_we && !raw_req;   // it stays up after an ADF's last write
    assign mem_addr = raw_req ? raw_addr : {2'd0, adf_addr};
    wire adf_pulse = sh[15] && cell_cnt >= 6'd24 && cell_cnt < 6'd32;
    assign index_n = !(sel && turning && (raw ? raw_index : word_n < 13'd64));
    assign rd_n    = !(sel && turning && !wr_gate && (raw ? raw_pulse : adf_pulse));

    // Reader: load the sector and its checksum while the header goes past. After a
    // step or a head change the new track is under the head at once, so the header
    // follows it, and a sector whose data has yet to come is loaded again.
    logic [8:0]  load_n;                   // 256: loaded
    logic        load_busy, stale;         // stale: the memory still answers for another track
    logic        valid;                    // the sector's data is, or will be, right
    logic [7:0]  track_q;
    logic [31:0] sum;
    wire  [15:0] half = (mem_rdata ^ (mem_rdata >> 1)) & 16'h5555;
    wire  [31:0] info = {8'hFF, track, 4'd0, sector, 4'd0, 4'd11 - sector};
    wire  [31:0] info_sum = (info ^ (info >> 1)) & 32'h55555555;

    // The word that starts at the next word boundary.
    wire  [12:0] word_next = word_n == TRACK_WORDS - 13'd1 ? 13'd0 : word_n + 13'd1;
    logic [9:0]  off_next;
    logic [3:0]  sector_next;
    always_comb begin
        off_next = off + 10'd1; sector_next = sector;
        if (word_next == 0) begin off_next = '0; sector_next = '0; end
        else if (in_gap) off_next = '0;
        else if (off == 10'(SECTOR_WORDS - 13'd1)) begin off_next = '0; sector_next = sector + 4'd1; end
    end
    wire formatted = cyl < 7'd80 && !raw;
    wire sector_begins = turning && word_end && off_next == 0;
    wire track_changes = turning && track != track_q && !sector_begins;
    wire in_time = !in_gap && off < 10'd28;      // before the checksum and the data
    wire load_start = !wr_gate && formatted && ((sector_begins && sector_next != 4'd11) || (track_changes && in_time));
    assign buf_ra = wr_gate ? widx : 8'(off_next - 10'd32);
    logic [15:0] plain;
    always_comb begin
        plain = 16'd0;
        if (sector_next != 4'd11 && formatted)
            case (off_next)
                10'd4:  plain = info[31:16] >> 1;
                10'd5:  plain = info[15:0] >> 1;
                10'd6:  plain = info[31:16];
                10'd7:  plain = info[15:0];
                10'd26: plain = info_sum[31:16];
                10'd27: plain = info_sum[15:0];
                10'd30: plain = sum[31:16];
                10'd31: plain = sum[15:0];
                default:
                    if (off_next >= 10'd288) plain = buf_q;
                    else if (off_next >= 10'd32) plain = buf_q >> 1;
            endcase
        // Data that isn't right must not look right: zeros with a wrong checksum.
        if (!valid && off_next >= 10'd28) plain = off_next < 10'd32 && formatted ? 16'hFFFF : 16'd0;
    end
    wire sync_word = formatted && sector_next != 4'd11 && (off_next == 10'd2 || off_next == 10'd3);

    always_ff @(posedge clk) begin
        if (rst) begin
            cell_cnt <= '0; bit_n <= '0; word_n <= '0; off <= '0; sector <= '0; sh <= 16'hAAAA;
            valid <= 1'b0; track_q <= '0;
        end else if (turning) begin
            cell_cnt <= cell_end ? 6'd0 : cell_cnt + 6'd1;
            if (cell_end) begin
                bit_n <= bit_n + 4'd1;
                sh <= {sh[14:0], 1'b0};
            end
            if (word_end) begin
                word_n <= word_next; off <= off_next; sector <= sector_next;
                sh <= sync_word ? 16'h4489 : mfm(plain, sh[15]);
            end
            if (sector_begins || track_changes) begin
                track_q <= track;
                valid <= formatted && (sector_begins ? sector_next != 4'd11 : in_time);
            end
            if (off >= 10'd28 && load_n != 9'd256) valid <= 1'b0;
        end
    end

    // Writer: recover the bits, find the sync, decode sectors. ------------------
    logic [5:0]  wcell;
    logic        wseen, wsync;
    logic [15:0] wsh;
    logic [3:0]  wbit;
    logic [9:0]  woff;                     // words since the second sync word
    logic [3:0]  wsector;
    logic [15:0] info_lo;
    wire wbit_end = wcell == 6'd55;
    wire [15:0] wsh_next = {wsh[14:0], wseen | wr_pulse};
    wire wword_end = wr_gate && wbit_end && wsync && wbit == 4'd15;
    assign widx = 8'(woff - 10'd28);
    wire wdata_even = woff >= 10'd284 && woff < 10'd540;
    logic        wstore;
    logic [7:0]  wstore_i;
    logic [15:0] wstore_d;
    always_ff @(posedge clk) begin
        wstore <= 1'b0;
        if (rst || !wr_gate) begin
            wcell <= '0; wseen <= 1'b0; wsync <= 1'b0; wsh <= '0; wbit <= '0; woff <= '0; wsector <= '1;
            wstore_i <= '0; wstore_d <= '0; info_lo <= '0;
        end else if (sel && turning) begin
            wcell <= wr_pulse ? 6'd28 : wbit_end ? 6'd0 : wcell + 6'd1;
            wseen <= wbit_end ? 1'b0 : wseen | wr_pulse;
            if (wbit_end) begin
                wsh <= wsh_next; wbit <= wbit + 4'd1;
                if (wword_end) begin
                    woff <= woff + 10'd1;
                    if (wdata_even && wsector < 4'd11) begin
                        wstore <= 1'b1; wstore_i <= widx;
                        wstore_d <= {buf_q[14:0], 1'b0} & 16'hAAAA | (wsh_next & 16'h5555);
                    end
                    if (woff == 10'd539) wsync <= 1'b0;
                end
                if (wsh_next == 16'h4489 && (!wsync || woff == 0)) begin
                    wsync <= 1'b1; wbit <= '0; woff <= '0; info_lo <= '0;
                end
                // Info long: odd bits in words 0-1, even bits in words 2-3. The
                // sector number is its third byte.
                if (wword_end && woff == 10'd1) info_lo <= wsh_next;
                if (wword_end && woff == 10'd3)
                    wsector <= {info_lo[10], wsh_next[10], info_lo[8], wsh_next[8]};
            end
        end
    end

    // Memory and buffer port. ---------------------------------------------------
    logic wait_ack;
    wire  adf_ack = mem_ack && adf_req;
    wire [10:0] track_base_q = {track_q, 3'b000} + {2'b00, track_q, 1'b0} + {3'b000, track_q};
    assign buf_we = wr_gate ? (wword_end && woff >= 10'd28 && woff < 10'd284) : (load_busy && adf_ack && !adf_we && !stale);
    assign buf_wa = wr_gate ? widx : load_n[7:0];
    assign buf_d  = wr_gate ? wsh_next : mem_rdata;
    wire can_write = !write_protect && formatted;
    assign writing = wr_gate && turning && !raw;
    always_ff @(posedge clk) begin
        if (rst) begin
            load_n <= 9'd256; load_busy <= 1'b0; sum <= '0; adf_req <= 1'b0; adf_we <= 1'b0;
            adf_addr <= '0; mem_wdata <= '0; wait_ack <= 1'b0; stale <= 1'b0;
        end else begin
            if (adf_ack) begin adf_req <= 1'b0; wait_ack <= 1'b0; stale <= 1'b0; end
            if (wr_gate) begin
                load_busy <= 1'b0;
                load_n <= 9'd256;
                if (wstore && can_write) begin
                    adf_req <= 1'b1; adf_we <= 1'b1; wait_ack <= 1'b1;
                    adf_addr <= {11'(track_base + 11'(wsector)), wstore_i}; mem_wdata <= wstore_d;
                end
            end else if (load_start) begin
                load_n <= '0; load_busy <= 1'b1; sum <= '0; stale <= wait_ack && !adf_ack;
            end else if (load_busy) begin
                if (!wait_ack && !adf_req) begin
                    if (load_n == 9'd256) load_busy <= 1'b0;
                    else begin
                        adf_req <= 1'b1; adf_we <= 1'b0; wait_ack <= 1'b1;
                        adf_addr <= {11'(track_base_q + 11'(sector)), load_n[7:0]};
                    end
                end else if (adf_ack && !adf_we && !stale) begin
                    load_n <= load_n + 9'd1;
                    if (load_n[0]) sum[15:0] <= sum[15:0] ^ half; else sum[31:16] <= sum[31:16] ^ half;
                end
            end
        end
    end
endmodule
