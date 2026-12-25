// SPDX-License-Identifier: GPL-3.0-or-later
`include "fes_pc386_atapi_cd.vh"
// The disc of cd32_drive.sv out of the host's window. The host runs the commands of an
// ATAPI drive (fes.media.atapi-cd): a request goes into its control page under a new
// number, and data comes back through a ring. Two commands are enough: the table of
// contents when a disc goes in, and whole sectors from some time to the lead-out,
// which music is read with too. A new request puts an end to the one before it.
module amiga_cd_link (
    input  logic         clk, rst,
    input  logic         ready,           // amiga_cd_unit
    output logic         busy,
    // cd32_drive.
    output logic         disc,
    output logic [6:0]   first_track, last_track,
    input  logic [6:0]   toc_track,
    output logic [23:0]  toc_data,
    input  logic         read_start, read_stop,
    input  logic [19:0]  read_from,
    output logic         word_valid,
    output logic [31:0]  word,
    input  logic         word_take,
    output logic         read_error,
    // The window (amiga_disk_link): held until done, which lasts one clock.
    output logic         req, we,
    output logic [27:4]  addr,
    output logic [15:0]  be,
    output logic [127:0] wdata,
    input  logic         done,
    input  logic [127:0] rdata
);
    localparam logic [27:4] PAGE     = 24'(`FES_PC386_ATAPI_CD_CONTROL_OFFSET >> 4),
                            RING     = 24'(`FES_PC386_ATAPI_CD_RING_OFFSET >> 4),
                            REQUEST  = PAGE + 24'(`FES_PC386_ATAPI_CD_REQUEST_OFFSET >> 4),
                            CONSUMED = PAGE + 24'(`FES_PC386_ATAPI_CD_CONSUMED_OFFSET >> 4),
                            RESPONSE = PAGE + 24'(`FES_PC386_ATAPI_CD_RESPONSE_OFFSET >> 4),
                            PRODUCED = PAGE + 24'(`FES_PC386_ATAPI_CD_PRODUCED_OFFSET >> 4);
    localparam logic [17:0] RING_LAST = 18'(`FES_PC386_ATAPI_CD_RING_BYTES >> 4) - 18'd1;
    localparam logic [7:0]  READ_CD_MSF = 8'hB9, WHOLE = 8'hF8, READ_TOC = 8'h43;

    enum logic [3:0] {OFF, REST, PACKET, PACKET2, START, ASK, WAIT, LOOK, STREAM, FETCH, POLL, TELL} state;
    logic [19:0] lead_out;
    logic        contents;                // the request is for the table
    logic        live;                    // the request is what the drive wants to read
    logic        wanted;                  // the drive has asked for sectors
    logic [19:0] from;
    logic [31:0] number, total, fetched, there, told;    // bytes: read, in the ring, told the host
    logic [17:0] ring_at;
    logic [11:0] pause;
    logic [5:0]  retry;
    // Two beats: the one that leaves and the next.
    logic [127:0] now, next;
    logic        now_full, next_full;
    logic [1:0]  lane;
    logic [30:0] longs;                   // of the answer, that have left
    wire         streaming = state inside {STREAM, FETCH, POLL, TELL};
    wire         take = word_valid && (contents || word_take && !read_start && !read_stop);
    wire         stop = !ready || !contents && !live;
    logic [31:0] raw;
    assign raw  = now[32 * lane +: 32];
    assign word = {raw[7:0], raw[15:8], raw[23:16], raw[31:24]};
    assign word_valid = now_full && (contents ? streaming : live);
    assign busy = state != OFF;
    assign req = state inside {PACKET, PACKET2, START, ASK, LOOK, FETCH, POLL, TELL};
    assign we  = state inside {PACKET, PACKET2, START, ASK, TELL};
    wire  [95:0] packet = contents ? {24'd0, 8'h24, 8'h03, 40'd0, 8'h02, READ_TOC}    // 804 bytes, in minutes
        : {16'd0, WHOLE, 1'b0, lead_out[6:0], 2'd0, lead_out[12:7], 1'b0, lead_out[19:13],
           1'b0, from[6:0], 2'd0, from[12:7], 1'b0, from[19:13], 16'd0, READ_CD_MSF};
    always_comb begin
        addr = REQUEST; be = 16'h00FF; wdata = '0;
        case (state)
            PACKET:  begin be = 16'hFF00; wdata = {packet[63:0], 64'd0}; end
            PACKET2: begin addr = REQUEST + 24'd1; wdata = {96'd0, packet[95:64]}; end
            START:   begin addr = CONSUMED; wdata = {64'd0, number, 32'd0}; end
            ASK:     wdata = {64'd0, 32'h0000_0800, number};
            LOOK:    begin addr = RESPONSE; be = '1; end
            FETCH:   begin addr = RING + 24'(ring_at); be = '1; end
            POLL:    addr = PRODUCED;
            TELL:    begin addr = CONSUMED; wdata = {64'd0, number, fetched}; end
            default: ;
        endcase
    end

    // The table of contents, by track; the lead-out is 0.
    logic [23:0] toc [128];
    logic [6:0]  toc_at;
    logic [3:0]  toc_control;
    wire         toc_we = take && contents && longs != 0 && !longs[0];
    always_ff @(posedge clk) begin
        if (toc_we) toc[toc_at] <= {toc_control, word[22:16], word[13:8], word[6:0]};
        toc_data <= toc[toc_track];
    end

    wire more = fetched < total;
    always_ff @(posedge clk)
        if (rst) begin
            state <= OFF; {contents, wanted, from, number, total, fetched, there, told, ring_at, pause, retry} <= '0;
            {now, next, now_full, next_full, lane, longs, disc, read_error, live, first_track, last_track, toc_at, toc_control, lead_out} <= '0;
        end else begin
            read_error <= 1'b0;
            if (toc_we && toc_at == 0) lead_out <= {word[22:16], word[13:8], word[6:0]};
            if (pause != 0) pause <= pause - 12'd1;
            if (take) begin
                lane <= lane + 2'd1; longs <= longs + 31'd1;
                if (lane == 2'd3) begin now <= next; now_full <= next_full; next_full <= 1'b0; end
                if (longs[30:0] + 31'd1 == {1'b0, total[31:2]}) begin now_full <= 1'b0; next_full <= 1'b0; end
            end
            // The table: a head with the tracks' numbers, then two longs for each.
            if (take && contents) begin
                if (longs == 0) begin first_track <= word[14:8]; last_track <= word[6:0]; end
                else if (longs[0]) begin toc_at <= word[15:8] == 8'hAA ? 7'd0 : word[14:8]; toc_control <= word[19:16]; end
            end

            case (state)
                OFF: if (ready) begin
                    contents <= 1'b1; disc <= 1'b0; state <= PACKET; number <= number + 32'd1;
                end
                REST: if (!ready) state <= OFF;
                    else if (contents && !disc) begin                // the table did not come: again, in a while
                        if (pause == 0) begin
                            pause <= '1; retry <= retry + 6'd1;
                            if (retry == '1) begin state <= PACKET; number <= number + 32'd1; end
                        end
                    end else if (wanted) begin
                        wanted <= 1'b0; contents <= 1'b0; live <= 1'b1; state <= PACKET; number <= number + 32'd1;
                    end
                PACKET:  if (done) state <= PACKET2;
                PACKET2: if (done) state <= START;
                START:   if (done) state <= ASK;
                ASK: if (done) begin
                    state <= WAIT; pause <= '0; {fetched, there, told, ring_at, longs, lane, now_full, next_full} <= '0;
                end
                WAIT: if (stop) state <= REST; else if (pause == 0) state <= LOOK;
                LOOK: if (done) begin
                    pause <= 12'd127; state <= WAIT;
                    if (rdata[31:0] == number) begin
                        total <= rdata[95:64]; state <= STREAM;
                        if (rdata[33:32] != 2'(`FES_PC386_ATAPI_CD_DIR_IN) || rdata[95:64] == 0) begin
                            state <= REST; pause <= '1; live <= 1'b0; read_error <= !contents && live && !read_start && !read_stop;
                        end
                    end
                end
                STREAM: if (stop) begin state <= REST; {now_full, next_full} <= '0; end
                    else if (!next_full && more && (there >= fetched + 32'd16 || there == total)) state <= FETCH;
                    else if (fetched - told >= 32'd4096) state <= TELL;
                    else if (more && !next_full && pause == 0) state <= POLL;
                    else if (!more && !now_full) begin
                        state <= REST;
                        if (contents) disc <= 1'b1;
                    end
                FETCH: if (done) begin
                    state <= STREAM; fetched <= fetched + 32'd16;
                    ring_at <= ring_at == RING_LAST ? 18'd0 : ring_at + 18'd1;
                    if (!now_full || take && lane == 2'd3) begin now <= rdata; now_full <= 1'b1; end
                    else begin next <= rdata; next_full <= 1'b1; end
                end
                POLL: if (done) begin
                    state <= STREAM; pause <= 12'd255;
                    if (rdata[63:32] == number) there <= rdata[31:0];
                end
                TELL: if (done) begin state <= STREAM; told <= fetched; end
                default: state <= OFF;
            endcase
            if (!ready) disc <= 1'b0;
            if (read_start) begin wanted <= 1'b1; from <= read_from; live <= 1'b0; end
            else if (read_stop) begin wanted <= 1'b0; live <= 1'b0; end
            if (!disc) {wanted, live} <= '0;
        end
endmodule
