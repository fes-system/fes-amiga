// SPDX-License-Identifier: GPL-3.0-or-later
// Cuts the visible picture out of the video stream and packs it as RGB565,
// eight pixels to a 128-bit beat with the first in the low bits, for
// fes_de25_raw_capture_dyn.
//
// The picture is what a 4:3 screen shows: 52 us by 286 lines PAL and 52.5 us by
// 240 lines NTSC, centred on the standard 640-pixel display window. A line
// starts at x = left, 14 MHz pixels from the start of Agnus's line, and may go on
// into the next line. Each field of an interlaced picture is a frame.
//
// Software on ECS and AGA machines can switch between the two (BEAMCON0), so the
// length of the last fields, not the machine's own standard, chooses the picture.
// It takes two of a kind, because a write to VPOSW can cut one field short. Until
// then a field may end before its picture does: it is no frame.
//
// A 14 MHz pixel takes two clocks, and the colour can differ in the second: then
// it is two pixels of ECS Denise's super high resolution, and the picture gets
// the mean of both, as a monitor of the time would show.
module amiga_picture (
    input  logic         clk, rst,
    input  logic         ntsc,               // what the machine starts in
    input  logic         phase0,             // 1 in the first clock of a pixel
    input  logic [23:0]  rgb,
    input  logic [9:0]   video_x,
    input  logic [10:0]  video_y,
    output logic         line_we,
    output logic [9:0]   line_y,
    output logic [6:0]   line_beat,
    output logic [127:0] line_data,
    output logic         frame_done,
    output logic [9:0]   frame_width, frame_height,
    output logic [6:0]   frame_beats
);
    logic         short_field, last_short;    // 262 or 263 lines instead of 312 or 313
    logic [10:0]  line;                       // the line before this pixel
    always_ff @(posedge clk)
        if (rst) begin
            short_field <= ntsc; last_short <= ntsc; line <= '0;
        end else if (phase0) begin
            line <= video_y;
            if (video_y < line) begin
                last_short <= line < 11'd288;
                if (last_short == (line < 11'd288)) short_field <= last_short;
            end
        end
    // Horizontal blanking ends at x = 212, so the NTSC picture sits three pixels
    // to the right of the centre.
    wire [9:0] left  = short_field ? 10'd212 : 10'd214;
    wire [8:0] top   = short_field ? 9'd21 : 9'd26;
    wire [6:0] beats = short_field ? 7'd94 : 7'd92;
    wire [8:0] lines = short_field ? 9'd240 : 9'd286;
    assign frame_width  = {beats, 3'b000};
    assign frame_height = {1'b0, lines};
    assign frame_beats  = beats;

    wire [10:0] y = video_y - 11'(top);
    logic       start;                        // the pixel in half is the first of a line
    logic         running, last;
    logic [9:0]   count;                      // pixels of the line so far
    logic [111:0] pixels;                     // the last seven
    wire [9:0]    at = start ? 10'd0 : count;
    function automatic logic [15:0] rgb565(input logic [23:0] c);
        return {c[23:19], c[15:10], c[7:3]};
    endfunction
    logic [15:0]  half;                       // the pixel's first clock
    logic [8:0]   half_y;
    wire  [15:0]  now = rgb565(rgb);
    wire  [15:0]  mean = {5'((6'(half[15:11]) + 6'(now[15:11])) >> 1), 6'((7'(half[10:5]) + 7'(now[10:5])) >> 1),
                          5'((6'(half[4:0]) + 6'(now[4:0])) >> 1)};
    always_ff @(posedge clk)
        if (phase0) begin
            half <= now; half_y <= y[8:0];
            start <= video_x == left && video_y >= 11'(top) && y < 11'(lines);
        end

    always_ff @(posedge clk) begin
        line_we <= 1'b0;
        last <= 1'b0;
        frame_done <= last;
        if (rst) begin
            running <= 1'b0; count <= '0; pixels <= '0; line_y <= '0; line_beat <= '0; line_data <= '0;
        end else if (!phase0 && (start || running)) begin
            pixels <= {mean, pixels[111:16]};
            count  <= at + 10'd1;
            running <= at != frame_width - 10'd1;
            if (start) line_y <= {1'b0, half_y};
            if (at[2:0] == 3'd7) begin
                line_we   <= 1'b1;
                line_beat <= at[9:3];
                line_data <= {mean, pixels};
                last      <= at[9:3] == beats - 7'd1 && line_y == frame_height - 10'd1;
            end
        end
    end
endmodule
