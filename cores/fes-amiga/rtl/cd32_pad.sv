// SPDX-License-Identifier: GPL-3.0-or-later
// A CD32 controller in one port. While the computer holds pin 5 low, it shifts its
// buttons out on pin 9, one with each rise of pin 6: blue, red, yellow, green, right
// shoulder, left shoulder, play, then a one, then zeros, which tell it from a
// joystick. A pressed button is low. Otherwise it is a joystick with two buttons:
// red on pin 6 and blue on pin 9. The bits are driven both ways: Lotus Trilogy sets
// START in POTGO, which discharges pin 9 for eight lines, and reads the pad meanwhile.
module cd32_pad (
    input  logic       clk, rst,
    input  logic [6:0] buttons,           // {play, left, right, green, yellow, red, blue}, high when pressed
    input  logic       pin5_low,
    input  logic       pin6_out, pin6,    // the computer drives pin 6, and with what
    output logic       fire_n, pin9, pin9_driven
);
    logic [7:0] shift;
    logic       clock_q;
    wire        clock = !pin6_out || pin6;
    always_ff @(posedge clk)
        if (rst || !pin5_low) begin
            shift <= {1'b1, ~buttons}; clock_q <= 1'b1;
        end else begin
            clock_q <= clock;
            if (clock && !clock_q) shift <= shift >> 1;
        end
    assign fire_n = pin5_low || !buttons[1];
    assign pin9_driven = pin5_low;
    assign pin9   = pin5_low ? shift[0] : !buttons[0];
endmodule
