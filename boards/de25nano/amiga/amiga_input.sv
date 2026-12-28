// SPDX-License-Identifier: GPL-3.0-or-later
// The host's keyboard, mouse and pads on the A500's connectors.
//
// The keyboard comes as the state of every key, by USB usage. Changes go to
// the Amiga's keyboard as raw key codes. Mouse movement comes as signed
// counts and leaves as the quadrature signals of an Amiga mouse in port 0. The
// first pad is a joystick in port 1. The second shares port 0 with the mouse:
// a press takes the port, a mouse report gives it back.
//
// A CD32's controller has seven buttons beside its directions, and the host's pads
// have four: red, blue and play are the first, the second and Start. While Select is
// held, the first two are green and yellow, and left and right the shoulder buttons.
module amiga_input #(
    parameter bit CD32 = 1'b0
) (
    input  logic         clk, rst,
    // Usages 00 to 7F, then the modifiers E0 to E7.
    input  logic [143:0] keys,
    // Two pads of eight: up, down, left, right, first and second button, Select, Start.
    input  logic [15:0]  pads,
    input  logic         mouse_valid,
    input  logic signed [15:0] mouse_dx, mouse_dy,
    input  logic [1:0]   mouse_buttons,             // {right, left}
    // To the keyboard.
    output logic         key_valid, key_up,
    output logic [6:0]   key_code,
    input  logic         key_ready,
    // The ports, active low: {right, left, down, up} and {second, first} button.
    output logic [3:0]   joy0_n, joy1_n,
    output logic [1:0]   fire0_n, fire1_n,
    // For cd32_pad.sv: {play, left, right, green, yellow, red, blue}, high when pressed.
    output logic         pad_in_port0,
    output logic [6:0]   pad0, pad1
);
    // Raw key codes by usage; FF has no key. Help is Insert, the A500's keypad
    // parentheses are Num Lock and Scroll Lock, and the Menu key doubles as right
    // Amiga, which many keyboards lack.
    localparam logic [7:0] RAW [136] = '{
        8'hFF, 8'hFF, 8'hFF, 8'hFF, 8'h20, 8'h35, 8'h33, 8'h22,    // 00  - - - - A B C D
        8'h12, 8'h23, 8'h24, 8'h25, 8'h17, 8'h26, 8'h27, 8'h28,    // 08  E F G H I J K L
        8'h37, 8'h36, 8'h18, 8'h19, 8'h10, 8'h13, 8'h21, 8'h14,    // 10  M N O P Q R S T
        8'h16, 8'h34, 8'h11, 8'h32, 8'h15, 8'h31, 8'h01, 8'h02,    // 18  U V W X Y Z 1 2
        8'h03, 8'h04, 8'h05, 8'h06, 8'h07, 8'h08, 8'h09, 8'h0A,    // 20  3 4 5 6 7 8 9 0
        8'h44, 8'h45, 8'h41, 8'h42, 8'h40, 8'h0B, 8'h0C, 8'h1A,    // 28  Enter Esc Bksp Tab Space - = [
        8'h1B, 8'h0D, 8'h2B, 8'h29, 8'h2A, 8'h00, 8'h38, 8'h39,    // 30  ] \ # ; ' ` , .
        8'h3A, 8'h62, 8'h50, 8'h51, 8'h52, 8'h53, 8'h54, 8'h55,    // 38  / Caps F1 F2 F3 F4 F5 F6
        8'h56, 8'h57, 8'h58, 8'h59, 8'hFF, 8'hFF, 8'hFF, 8'h5B,    // 40  F7 F8 F9 F10 F11 F12 PrtSc ScrLk
        8'hFF, 8'h5F, 8'hFF, 8'hFF, 8'h46, 8'hFF, 8'hFF, 8'h4E,    // 48  Pause Ins Home PgUp Del End PgDn Right
        8'h4F, 8'h4D, 8'h4C, 8'h5A, 8'h5C, 8'h5D, 8'h4A, 8'h5E,    // 50  Left Down Up NumLk / * - +
        8'h43, 8'h1D, 8'h1E, 8'h1F, 8'h2D, 8'h2E, 8'h2F, 8'h3D,    // 58  Enter 1 2 3 4 5 6 7
        8'h3E, 8'h3F, 8'h0F, 8'h3C, 8'h30, 8'h67, 8'hFF, 8'hFF,    // 60  8 9 0 . <> Menu
        8'hFF, 8'hFF, 8'hFF, 8'hFF, 8'hFF, 8'hFF, 8'hFF, 8'hFF,    // 68
        8'hFF, 8'hFF, 8'hFF, 8'hFF, 8'hFF, 8'hFF, 8'hFF, 8'hFF,    // 70
        8'hFF, 8'hFF, 8'hFF, 8'hFF, 8'hFF, 8'hFF, 8'hFF, 8'hFF,    // 78
        8'h63, 8'h60, 8'h64, 8'h66, 8'h63, 8'h61, 8'h65, 8'h67     // E0  Ctrl Shift Alt GUI, left then right
    };

    // One key is looked at every two clocks: fetched, then compared.
    logic [135:0] sent;                       // as the Amiga knows them
    logic [7:0]   n, raw;
    logic         look, now, was;
    always_ff @(posedge clk) begin
        key_valid <= 1'b0;
        if (rst) begin
            sent <= '0; n <= '0; look <= 1'b0; raw <= '1; now <= 1'b0; was <= 1'b0;
            key_up <= 1'b0; key_code <= '0;
        end else if (!look) begin
            look <= 1'b1;
            {raw, now, was} <= {RAW[n], keys[n], sent[n]};
        end else begin
            look <= 1'b0;
            if (now == was || raw[7] || key_ready) n <= n == 8'd135 ? 8'd0 : n + 8'd1;
            if (now != was && !raw[7] && key_ready) begin
                key_valid <= 1'b1; key_code <= raw[6:0]; key_up <= !now;
                sent[n] <= now;
            end
        end
    end

    // Mouse. Software reads the counters once a frame and takes the difference as
    // a signed byte, so movement leaves at one count in 5000 clocks, about 113
    // in a frame. What a fast hand adds beyond about a frame is dropped: sent
    // later, it would keep the pointer moving after the hand has stopped.
    localparam logic [12:0] STEP = 13'd4999;
    localparam logic signed [16:0] MOST = 17'sd128;
    function automatic logic signed [16:0] clip(input logic signed [16:0] v);
        return v > MOST ? MOST : v < -MOST ? -MOST : v;
    endfunction
    logic [12:0]        pace;
    logic signed [16:0] left_x, left_y;       // counts still to be sent
    logic [1:0]         x, y, held;
    wire                step = pace == STEP;
    wire signed [16:0]  to_x = !step || left_x == 0 ? 17'sd0 : left_x > 0 ? 17'sd1 : -17'sd1;
    wire signed [16:0]  to_y = !step || left_y == 0 ? 17'sd0 : left_y > 0 ? 17'sd1 : -17'sd1;
    always_ff @(posedge clk)
        if (rst) begin
            pace <= '0; left_x <= '0; left_y <= '0; x <= '0; y <= '0; held <= '0;
        end else begin
            pace   <= step ? 13'd0 : pace + 13'd1;
            left_x <= clip(left_x - to_x + (mouse_valid ? 17'(mouse_dx) : 17'sd0));
            left_y <= clip(left_y - to_y + (mouse_valid ? 17'(mouse_dy) : 17'sd0));
            x <= x + to_x[1:0];
            y <= y + to_y[1:0];
            if (mouse_valid) held <= mouse_buttons;
        end

    // The counter's low bits are {HQ, HQ ^ H} and {VQ, VQ ^ V}, and right, left,
    // down and up are the pins of HQ, VQ, H and V.
    wire [3:0] mouse_lines = {x[1], y[1], x[1] ^ x[0], y[1] ^ y[0]};
    function automatic logic [3:0] directions(input logic [7:0] pad);
        return {pad[3:2] & ~{2{CD32 && pad[6]}}, pad[1:0]};
    endfunction
    function automatic logic [6:0] buttons(input logic [7:0] pad);
        return pad[6] ? {pad[7], pad[2], pad[3], pad[4], pad[5], 2'b00} : {pad[7], 4'd0, pad[4], pad[5]};
    endfunction
    always_ff @(posedge clk) begin
        if (rst || mouse_valid) pad_in_port0 <= 1'b0;
        else if (pads[13:8] != 0 || CD32 && pads[15]) pad_in_port0 <= 1'b1;
        pad0    <= buttons(pads[15:8]);
        pad1    <= buttons(pads[7:0]);
        joy0_n  <= ~(pad_in_port0 ? directions(pads[15:8]) : mouse_lines);
        fire0_n <= ~(pad_in_port0 ? pads[13:12] : held);
        joy1_n  <= ~directions(pads[7:0]);
        fire1_n <= ~pads[5:4];
    end
    wire unused = &{1'b0, keys[143:136]};
endmodule
