// SPDX-License-Identifier: GPL-3.0-or-later
// Cuts the visible picture out of the video stream and packs it as RGB565,
// eight pixels to a 128-bit beat with the first in the low bits, for
// fes_de25_raw_capture_dyn.
//
// The picture is what a 4:3 screen shows: 52 us by 286 lines PAL and 52.5 us by
// 240 lines NTSC, centred on the standard 640-pixel display window. A line
// starts at x = LEFT, 14 MHz pixels from the start of Agnus's line, and may go on
// into the next line. Each field of an interlaced picture is a frame.
module amiga_picture #(
    parameter bit NTSC = 1'b0
) (
    input  logic         clk, rst,
    input  logic         pixel_ce,
    input  logic [11:0]  rgb,
    input  logic [9:0]   video_x,
    input  logic [8:0]   video_y,
    output logic         line_we,
    output logic [9:0]   line_y,
    output logic [6:0]   line_beat,
    output logic [127:0] line_data,
    output logic         frame_done,
    output logic [9:0]   frame_width, frame_height,
    output logic [6:0]   frame_beats
);
    // Horizontal blanking ends at x = 212, so the NTSC picture sits three pixels
    // to the right of the centre.
    localparam logic [9:0] LEFT  = NTSC ? 10'd212 : 10'd214;
    localparam logic [8:0] TOP   = NTSC ? 9'd21 : 9'd26;
    localparam logic [6:0] BEATS = NTSC ? 7'd94 : 7'd92;
    localparam logic [8:0] LINES = NTSC ? 9'd240 : 9'd286;
    assign frame_width  = {BEATS, 3'b000};
    assign frame_height = {1'b0, LINES};
    assign frame_beats  = BEATS;

    wire [8:0] y = video_y - TOP;
    wire       start = video_x == LEFT && video_y >= TOP && y < LINES;
    logic         running, last;
    logic [9:0]   count;                      // pixels of the line so far
    logic [111:0] pixels;                     // the last seven
    wire [9:0]    at = start ? 10'd0 : count;
    wire [15:0]   rgb565 = {rgb[11:8], rgb[11], rgb[7:4], rgb[7:6], rgb[3:0], rgb[3]};

    always_ff @(posedge clk) begin
        line_we <= 1'b0;
        last <= 1'b0;
        frame_done <= last;
        if (rst) begin
            running <= 1'b0; count <= '0; pixels <= '0; line_y <= '0; line_beat <= '0; line_data <= '0;
        end else if (pixel_ce && (start || running)) begin
            pixels <= {rgb565, pixels[111:16]};
            count  <= at + 10'd1;
            running <= at != frame_width - 10'd1;
            if (start) line_y <= {1'b0, y};
            if (at[2:0] == 3'd7) begin
                line_we   <= 1'b1;
                line_beat <= at[9:3];
                line_data <= {rgb565, pixels};
                last      <= at[9:3] == BEATS - 7'd1 && line_y == frame_height - 10'd1;
            end
        end
    end
endmodule
