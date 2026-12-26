// SPDX-License-Identifier: GPL-3.0-or-later
// The CD32's save memory: a 24C08, 1 KiB behind an I2C bus. Writes take no time.
//
// The ROM pulls both lines low in one write to begin a transfer, which the chip
// must take as a start. So a start is data falling when the clock was high before,
// whatever the clock does; a stop needs the clock high before and after.
module eeprom_24c08 (
    input  logic       clk, rst,
    input  logic       scl, sda_i,        // the lines, with what this chip does to them
    output logic       sda_o,             // 0 pulls low
    // The other port: whoever keeps the contents. Not while a write comes in (we).
    input  logic       host_we,
    input  logic [9:0] host_addr,
    input  logic [7:0] host_wdata,
    output logic [7:0] rdata,             // of host_addr, two clocks later, while idle
    output logic       idle,
    output logic       changed            // one clock: the machine wrote a byte
);
    logic [7:0] mem [1024];
    logic [9:0] address, raddr;
    logic       we;
    logic [7:0] wbyte;
    assign raddr = idle ? host_addr : address;
    always_ff @(posedge clk) begin
        if (we || host_we) mem[we ? address : host_addr] <= we ? wbyte : host_wdata;
        rdata <= mem[raddr];
        changed <= we;                    // a reset doesn't stop the write either
    end

    // n counts the clock pulses of a byte: eight bits and an acknowledge.
    logic       scl_q, sda_q, enough;
    logic [3:0] n;
    logic [7:0] shift;
    enum logic [2:0] {IDLE, DEVICE, WORD, WRITE, READ} state;
    wire        rise = scl && !scl_q, fall = !scl && scl_q;
    assign idle = state == IDLE;
    always_ff @(posedge clk)
        if (rst) begin
            {scl_q, sda_q, sda_o} <= '1; state <= IDLE; {n, shift, address, we, wbyte, enough} <= '0;
        end else begin
            scl_q <= scl; sda_q <= sda_i; we <= 1'b0;
            if (we) address[3:0] <= address[3:0] + 4'd1;        // stays in its page of 16
            if (scl_q && sda_q && !sda_i) begin
                state <= DEVICE; n <= '0; sda_o <= 1'b1;
            end else if (scl_q && scl && !sda_q && sda_i) begin
                state <= IDLE; sda_o <= 1'b1;
            end else if (state != IDLE && rise) begin
                n <= n + 4'd1;
                if (n < 4'd8 && state != READ) shift <= {shift[6:0], sda_i};
                if (n == 4'd8) enough <= sda_i;
            end else if (state == READ && fall) begin
                if (n == 4'd8) begin sda_o <= 1'b1; address <= address + 10'd1; end
                else if (n != 4'd9) begin sda_o <= shift[7]; shift <= {shift[6:0], 1'b1}; end
                else if (enough) state <= IDLE;
                else begin n <= '0; {sda_o, shift} <= {rdata, 1'b1}; end
            end else if (state != IDLE && fall) begin
                if (n == 4'd8) begin
                    sda_o <= 1'b0;
                    case (state)
                        DEVICE: if (shift[7:4] != 4'b1010) begin state <= IDLE; sda_o <= 1'b1; end
                            else address[9:8] <= shift[2:1];
                        WORD:    address[7:0] <= shift;
                        default: begin we <= 1'b1; wbyte <= shift; end
                    endcase
                end else if (n == 4'd9) begin
                    n <= '0; sda_o <= 1'b1;
                    case (state)
                        DEVICE:  if (shift[0]) begin state <= READ; {sda_o, shift} <= {rdata, 1'b1}; end else state <= WORD;
                        default: state <= WRITE;
                    endcase
                end
            end
        end
endmodule
