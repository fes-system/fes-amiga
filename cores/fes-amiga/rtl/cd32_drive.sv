// SPDX-License-Identifier: GPL-3.0-or-later
// The CD32's drive: the controller that takes commands from Akiko and answers them,
// and what it does with a disc. The commands were read off the ROM's cd.device
// (docs/cd32.md); mechanics, and so the time that anything takes, are guesses.
//
// The disc is somebody else's: the host's image on the DE25, a file in simulation.
// Times are minutes, seconds and frames in binary, counted from the start of the
// disc's lead-in, so that the first track starts at 00:02:00.
module cd32_drive #(
    parameter int PAL_HZ = 28_375_160, NTSC_HZ = 28_636_364,     // clk, by ntsc
    parameter int SEEK_MS = 20
) (
    input  logic        clk, rst, ntsc,

    // Akiko: bytes both ways, sectors in longs with the first byte on top.
    input  logic        tx_valid,
    input  logic [7:0]  tx_data,
    output logic        tx_ready,
    output logic        rx_valid,
    output logic [7:0]  rx_data,
    input  logic        rx_ready,
    input  logic        sec_open,
    output logic        sec_valid,
    output logic [31:0] sec_data,
    input  logic        sec_ready,
    output logic        sec_idle,         // not within a sector: if one was under way, it is off
    output logic        sub_valid,

    // The disc. toc_data answers toc_track a clock later: {control, minute, second,
    // frame} of a track's start, or of the lead-out for track 0.
    input  logic        disc,             // there is one, and its contents are known
    input  logic [6:0]  first_track, last_track,
    output logic [6:0]  toc_track,
    input  logic [23:0] toc_data,         // 4, 7, 6, 7 bits
    // Sectors of 2352 bytes, one after the other until the lead-out, from a time
    // that is given with read_start. word_take asks for the next long.
    output logic        read_start, read_stop,
    output logic [19:0] read_from,        // 7, 6, 7 bits
    input  logic        word_valid,
    input  logic [31:0] word,
    output logic        word_take,
    input  logic        read_error,       // no more will come

    output logic signed [15:0] audio_l, audio_r,
    output logic        led
);
    typedef struct packed {logic [6:0] m; logic [5:0] s; logic [6:0] f;} msf_t;
    localparam msf_t START = '{7'd0, 6'd2, 7'd0};        // where images begin

    function automatic logic [7:0] bcd(input logic [6:0] v);
        automatic logic [3:0] tens = '0;
        for (int i = 1; i < 10; i++) if (v >= 7'(10 * i)) tens = 4'(i);
        return {tens, 4'(v - 7'(10 * tens))};
    endfunction
    function automatic logic [6:0] binary(input logic [7:0] v);
        return 7'({v[7:4], 3'd0} + {2'd0, v[7:4], 1'b0} + {3'd0, v[3:0]});
    endfunction
    function automatic msf_t next(input msf_t t);
        next = t; next.f = t.f + 7'd1;
        if (t.f >= 7'd74) begin
            next.f = '0; next.s = t.s + 6'd1;
            if (t.s >= 6'd59) begin next.s = '0; next.m = t.m + 7'd1; end
        end
    endfunction
    // A second later, and a second earlier or zero.
    function automatic msf_t ahead(input msf_t t);
        ahead = t;
        if (t.s >= 6'd59) begin ahead.s = '0; ahead.m = t.m + 7'd1; end
        else ahead.s = t.s + 6'd1;
    endfunction
    function automatic msf_t back(input msf_t t);
        back = t;
        if (t.s != 0) back.s = t.s - 6'd1;
        else if (t.m != 0) begin back.s = 6'd59; back.m = t.m - 7'd1; end
        else back = '0;
    endfunction
    function automatic msf_t minus(input msf_t a, input msf_t b);
        automatic logic bf = a.f < b.f, bs = {1'b0, a.s} < {1'b0, b.s} + 7'(bf);
        minus.f = a.f - b.f + (bf ? 7'd75 : 7'd0);
        minus.s = a.s - b.s - 6'(bf) + (bs ? 6'd60 : 6'd0);
        minus.m = a.m - b.m - 7'(bs);
    endfunction

    // Time. One tick per stereo sample at normal speed; 588 of them are a sector. -----
    logic [24:0] rate, hz;
    assign hz = ntsc ? 25'(NTSC_HZ) : 25'(PAL_HZ);
    logic        tick;
    localparam logic [24:0] SAMPLES = 25'd44_100;
    always_ff @(posedge clk)
        if (rst) begin rate <= '0; tick <= 1'b0; end
        else begin
            tick <= rate + SAMPLES >= hz;
            rate <= rate + SAMPLES >= hz ? rate + SAMPLES - hz : rate + SAMPLES;
        end

    // Commands. ---------------------------------------------------------------------
    localparam logic [3:0] C_STOP = 4'd1, C_PAUSE = 4'd2, C_GO = 4'd3, C_PLAY = 4'd4, C_LED = 4'd5, C_POSITION = 4'd6, C_INFO = 4'd7;
    logic [7:0] cmd [12];
    logic [3:0] cmd_at, cmd_len;
    logic [7:0] sum;
    logic       run;                      // one clock: a good command is in cmd
    logic       bad;                      // the same for one with a wrong sum
    logic       answering;
    always_comb
        case (cmd[0][3:0])
            C_STOP, C_LED: cmd_len = 4'd2;
            C_PLAY:        cmd_len = 4'd12;
            4'd8:          cmd_len = 4'd4;
            default:       cmd_len = 4'd1;
        endcase
    assign tx_ready = !answering && !run && !bad;
    always_ff @(posedge clk)
        if (rst) begin
            cmd_at <= '0; sum <= '0; {run, bad} <= '0;
            for (int i = 0; i < 12; i++) cmd[i] <= '0;
        end else begin
            {run, bad} <= '0;
            if (tx_valid && tx_ready) begin
                sum <= sum + tx_data; cmd_at <= cmd_at + 4'd1;
                if (cmd_at != 0 && cmd_at == cmd_len) begin
                    run <= sum + tx_data == 8'hFF; bad <= sum + tx_data != 8'hFF;
                    cmd_at <= '0; sum <= '0;
                end else cmd[cmd_at] <= tx_data;
            end
        end
    wire  msf_t from = '{binary(cmd[1]), 6'(binary(cmd[2])), binary(cmd[3])};
    wire  msf_t to   = '{binary(cmd[4]), 6'(binary(cmd[5])), binary(cmd[6])};

    // What answers are about (below).
    typedef enum logic [2:0] {SHORT, POSITION, INFO, ENDED, CHANGED, ENTRY} answer_t;
    answer_t     answer;
    logic        out_busy, out_done, ended, told, known, wrong;
    wire         entry_out = out_done && answer == ENTRY;

    // What the disc does. --------------------------------------------------------------
    enum logic [2:0] {STILL, CONTENTS, SEEK, DATA, AUDIO} doing;
    logic        listing;                 // the table is coming, which needs no command 3
    logic        paused, playing, fast, fwd, rew, as_data, loud;
    msf_t        now, until_, out;        // out: the lead-out
    logic [9:0]  ticks;                   // of the sector's time
    logic        due;                     // the time for a sector has come
    logic [9:0]  at;                      // long within the sector
    logic        begun, lead;             // lead: before the first sector of the image
    logic [2:0]  scan;                    // sectors since the last jump
    logic [15:0] wait_ms;
    logic [14:0] ms;
    logic        finished;                // one clock: the play came to its end
    logic        broken;                  // the host has given up on this read
    wire         frame   = tick && ticks == 10'd587 || tick && fast && ticks == 10'd293;
    wire         reached = rew ? now <= until_ || now == '0 : now >= until_ || now >= out;
    wire  msf_t  jump    = fwd ? ahead(now) : back(now);
    wire  [14:0] millisecond = ntsc ? 15'(NTSC_HZ / 1000 - 1) : 15'(PAL_HZ / 1000 - 1);

    // The track that now is in: its start and control come from a walk over the
    // table that never ends. The table of contents uses the same port.
    logic [6:0]  track, entry;
    logic [1:0]  look;
    msf_t        track_from;
    logic [3:0]  control;
    wire  [3:0]  toc_control = toc_data[23:20];
    wire  msf_t  toc_time    = toc_data[19:0];
    logic [6:0]  probe;
    logic        toc_send, toc_ready;
    assign toc_track = probe;
    always_ff @(posedge clk)
        if (rst || !disc) begin
            track <= first_track; probe <= '0; look <= '0; track_from <= '0; control <= '0; out <= '1; toc_ready <= 1'b0;
        end else begin
            look <= look + 2'd1; toc_ready <= 1'b0;
            if (doing == CONTENTS) begin
                probe <= entry < 7'd3 ? (entry == 7'd0 ? first_track : entry == 7'd1 ? last_track : 7'd0) : entry - 7'd3 + first_track;
                toc_ready <= probe == (entry < 7'd3 ? (entry == 7'd0 ? first_track : entry == 7'd1 ? last_track : 7'd0) : entry - 7'd3 + first_track);
                look <= '0; track <= first_track;
            end else if (look == 2'd2) begin
                if (probe == 0) begin out <= toc_time; probe <= track; end
                else if (probe == track) begin
                    track_from <= toc_time; control <= toc_control;
                    if (now < toc_time && track != first_track) begin track <= first_track; probe <= first_track; end
                    else probe <= track == last_track ? 7'd0 : track + 7'd1;
                end else if (now >= toc_time) begin track <= probe; end
                else probe <= 7'd0;
                look <= '0;
            end
        end

    wire play = run && cmd[0][3:0] == C_PLAY;
    wire disc_gone = !disc && doing != STILL;
    assign word_take = (doing == DATA && !lead && begun && sec_ready) || (doing == AUDIO && !lead && begun && tick && !paused);
    assign sec_valid = doing == DATA && begun && (lead || word_valid || broken);
    assign sec_idle  = doing != DATA || !begun;
    assign sec_data  = lead || broken ? (at == 10'd3 ? {bcd(now.m), bcd({1'b0, now.s}), bcd(now.f), 7'd0, !broken} : 32'd0) : word;
    wire   moved     = doing == DATA ? sec_valid && sec_ready : doing == AUDIO && begun && !paused && tick && (lead || word_valid || broken);
    always_ff @(posedge clk)
        if (rst) begin
            doing <= STILL; paused <= 1'b1; led <= 1'b0; now <= '0; until_ <= '0; at <= '0; wait_ms <= '0; ms <= '0; scan <= '0; ticks <= '0;
            {listing, playing, fast, fwd, rew, as_data, due, begun, lead, finished, broken, read_start, read_stop, sub_valid, toc_send} <= '0;
            read_from <= '0; entry <= '0;
        end else begin
            {finished, read_start, read_stop, sub_valid} <= '0;
            ms <= ms == millisecond ? 15'd0 : ms + 15'd1;
            if (tick) ticks <= frame ? 10'd0 : ticks + 10'd1;
            if (frame) due <= 1'b1;
            if (read_error) broken <= 1'b1;
            if (toc_send && entry_out) toc_send <= 1'b0;
            sub_valid <= frame && playing;

            case (doing)
                CONTENTS: if (!listing) due <= 1'b0;
                    else if (due && toc_ready && !toc_send) toc_send <= 1'b1;
                    else if (toc_send && entry_out) begin
                        due <= 1'b0;
                        entry <= entry == 7'd3 + last_track - first_track ? 7'd0 : entry + 7'd1;
                    end
                SEEK: if (wait_ms != 0) begin if (ms == millisecond) wait_ms <= wait_ms - 16'd1; end
                    else if (!paused) begin
                        doing <= as_data ? DATA : AUDIO; {at, begun, due} <= '0; ticks <= '0;
                        lead <= now < START;
                    end
                DATA, AUDIO: begin
                    if (!begun) begin
                        if (reached) begin
                            doing <= STILL; read_stop <= 1'b1; playing <= 1'b0; finished <= playing;
                        end else if (doing == DATA ? due && sec_open && !paused : 1'b1) begin
                            begun <= 1'b1; due <= 1'b0; at <= '0;
                        end
                    end else if (moved) begin
                        at <= at + 10'd1;
                        if (at == 10'd587) begin
                            at <= '0; begun <= 1'b0; now <= next(now); lead <= next(now) < START;
                            scan <= scan + 3'd1;
                            if ((fwd || rew) && scan == 3'd5) begin
                                // Every sixth sector the scan jumps, by about a second.
                                scan <= '0; doing <= SEEK;
                                now <= jump; read_from <= jump < START ? START : jump;
                                read_start <= 1'b1; broken <= 1'b0;
                            end
                        end
                    end
                end
                default: ;
            endcase

            if (run)
                case (cmd[0][3:0])
                    C_STOP: begin
                        paused <= 1'b1; playing <= 1'b0; doing <= STILL; read_stop <= 1'b1;
                    end
                    C_PAUSE: {paused, listing} <= 2'b10;
                    C_GO:    {paused, listing} <= 2'b01;
                    C_LED:   led <= cmd[1][0];
                    default: ;
                endcase
            if (play && disc) begin
                now <= from; until_ <= to; {begun, due, playing, broken, fwd, rew} <= '0;
                at <= '0; scan <= '0; entry <= '0; wait_ms <= 16'(SEEK_MS);
                fast <= cmd[8][6]; as_data <= cmd[7][7];
                read_from <= from < START ? START : from;
                if (cmd[7] == 8'h03)      begin doing <= CONTENTS; listing <= 1'b1; read_stop <= 1'b1; end
                else if (cmd[7] == 8'h8F) begin doing <= STILL; read_stop <= 1'b1; end
                else begin
                    doing <= SEEK; read_start <= 1'b1;
                    if (!cmd[7][7]) begin playing <= 1'b1; fast <= 1'b0; {rew, fwd} <= cmd[7][3:2]; end
                end
            end
            if (disc_gone) begin
                doing <= STILL; read_stop <= 1'b1; playing <= 1'b0; finished <= playing;
            end
        end

    // Sound: a sample is held until the next one. A data track is silent.
    assign loud = doing == AUDIO && begun && !paused && !lead && word_valid && !control[2];
    always_ff @(posedge clk)
        if (rst) {audio_l, audio_r} <= '0;
        else if (tick) begin
            audio_l <= loud ? {word[23:16], word[31:24]} : 16'sd0;
            audio_r <= loud ? {word[7:0], word[15:8]} : 16'sd0;
        end

    // Answers. --------------------------------------------------------------------------
    // One at a time, a byte in about a tenth of a millisecond. The answer to a command
    // goes first, then news: the end of a play, another disc, the table of contents.
    logic [4:0]  out_at, out_len;
    logic [7:0]  out_sum, value, name;
    logic [11:0] gap;
    msf_t        q_now, q_rel;
    logic [7:0]  q_track, q_index;
    logic [3:0]  q_control;
    wire         refuse = play && !disc;
    wire  [7:0]  status = {wrong, 3'd0, playing || ended, 2'd0, disc};
    wire  [7:0]  point  = entry < 7'd3 ? 8'hA0 + 8'(entry) : bcd(entry - 7'd3 + first_track);
    always_comb begin
        case (answer)
            POSITION, ENTRY: out_len = 5'd15;
            INFO:            out_len = 5'd20;
            default:         out_len = 5'd2;
        endcase
        value = 8'h00;
        if (out_at == out_len)    value = ~out_sum;
        else if (out_at == 5'd0)  value = name;
        else if (out_at == 5'd1)  value = answer inside {ENDED, CHANGED} ? {7'd0, disc} : status;
        else if (answer == POSITION)
            case (out_at)
                5'd2:    value = {!disc, 7'd0};
                5'd3:    value = {q_control, 4'd1};
                5'd4:    value = q_track;
                5'd5:    value = q_index;
                5'd6:    value = bcd(q_rel.m);
                5'd7:    value = bcd({1'b0, q_rel.s});
                5'd8:    value = bcd(q_rel.f);
                5'd10:   value = bcd(q_now.m);
                5'd11:   value = bcd({1'b0, q_now.s});
                5'd12:   value = bcd(q_now.f);
                default: ;
            endcase
        else if (answer == ENTRY)
            case (out_at)
                5'd3:    value = {toc_control, 4'd1};
                5'd5:    value = point;
                5'd10:   value = entry == 7'd0 ? bcd(first_track) : entry == 7'd1 ? bcd(last_track) : bcd(toc_time.m);
                5'd11:   value = entry < 7'd2 ? 8'h00 : bcd({1'b0, toc_time.s});
                5'd12:   value = entry < 7'd2 ? 8'h00 : bcd(toc_time.f);
                default: ;
            endcase
    end
    assign rx_valid = out_busy && gap == 0;
    assign rx_data  = value;
    assign answering = out_busy || bad;
    always_ff @(posedge clk)
        if (rst) begin
            {out_busy, out_done, ended, told, known, wrong, out_at, out_sum, name, gap} <= '0;
            answer <= SHORT; {q_now, q_rel, q_track, q_index, q_control} <= '0;
        end else begin
            out_done <= 1'b0;
            if (gap != 0) gap <= gap - 12'd1;
            if (finished) ended <= 1'b1;
            if (play) ended <= 1'b0;
            if (rx_valid && rx_ready) begin
                gap <= '1; out_sum <= out_sum + value; out_at <= out_at + 5'd1;
                if (out_at == out_len) begin
                    out_busy <= 1'b0; out_done <= 1'b1;
                    if (answer == ENDED) ended <= 1'b0;
                end
            end
            if ((run || bad) && !(cmd[0][3:0] == C_LED && !cmd[1][7])) begin
                out_busy <= 1'b1; out_at <= '0; out_sum <= '0; name <= cmd[0]; wrong <= bad || refuse;
                answer <= cmd[0][3:0] == C_POSITION ? POSITION : cmd[0][3:0] == C_INFO ? INFO : SHORT;
                known <= 1'b1;
                if (cmd[0][3:0] == C_INFO) told <= disc;
                q_now <= now; q_control <= control;
                q_rel <= now < track_from ? minus(track_from, now) : minus(now, track_from);
                q_track <= bcd(track); q_index <= {7'd0, now >= track_from};
            end else if (!out_busy && !out_done && !run && !bad && cmd_at == 0 && !tx_valid) begin
                out_at <= '0; out_sum <= '0; wrong <= 1'b0;
                if (ended && !finished) begin out_busy <= 1'b1; answer <= ENDED; name <= 8'h04; end
                else if (known && told != disc) begin out_busy <= 1'b1; answer <= CHANGED; name <= 8'h0A; told <= disc; end
                else if (toc_send && doing == CONTENTS) begin out_busy <= 1'b1; answer <= ENTRY; name <= 8'h06; end
            end
        end
endmodule
