// SPDX-License-Identifier: GPL-3.0-or-later
// Fast RAM in the A1200's trapdoor: a 32-bit board that configures itself
// (AUTOCONFIG), so that the operating system finds it and puts it where it
// likes. It is not on the chip bus, so nothing the chips do slows a program in
// it. A board that isn't there never answers.
//
// The manufacturer and product numbers are those of the A500's (zorro.sv).
module a1200_fast_ram (
    input  logic        clk, rst,         // rst: the machine's, or the RESET instruction
    input  logic [1:0]  size,             // none, 2, 4, 8 MiB; changes only in reset
    // The CPU's bus.
    input  logic [23:0] cpu_addr,
    input  logic        cpu_as_n, cpu_rw,
    input  logic [1:0]  cpu_siz,
    input  logic [31:0] cpu_dout,
    // The machine's expansion port.
    output logic        exp_sel, exp_ready,
    output logic [31:0] exp_rdata,
    // The memory: a request is held until ack, which lasts one clock. The data of
    // a read comes with ack and stays until the next request.
    output logic        req, we,
    output logic [3:0]  be,               // bit 3 is the byte with the lowest address
    output logic [22:2] addr,
    output logic [31:0] wdata,
    input  logic        ack,
    input  logic [31:0] rdata
);
    localparam logic [15:0] MANUFACTURER = 16'd2011;
    localparam logic [7:0]  PRODUCT = 8'd80;

    // Configuration. ------------------------------------------------------------------
    logic       done, on;                 // done: has its address, or was told to be quiet
    logic       set, quiet;               // takes effect when the bus cycle ends
    logic [3:0] base;                     // A23..A20
    wire config_space = size != 2'd0 && !done && cpu_addr[23:16] == 8'hE8;

    // Registers of one nibble at even addresses. All but the first two read inverted.
    logic [2:0] code;
    always_comb
        case (size)
            2'd1:    code = 3'b110;
            2'd2:    code = 3'b111;
            default: code = 3'b000;
        endcase
    logic [3:0] nibble;
    always_comb
        case (cpu_addr[7:1])
            7'h00: nibble = 4'b1110;                       // Zorro II, memory
            7'h01: nibble = {1'b0, code};
            7'h02: nibble = ~PRODUCT[7:4];
            7'h03: nibble = ~PRODUCT[3:0];
            7'h04: nibble = ~4'h8;                         // wants to be in the 8 MiB space
            7'h08: nibble = ~MANUFACTURER[15:12];
            7'h09: nibble = ~MANUFACTURER[11:8];
            7'h0A: nibble = ~MANUFACTURER[7:4];
            7'h0B: nibble = ~MANUFACTURER[3:0];
            7'h20, 7'h21: nibble = 4'h0;                   // no interrupt pending
            default: nibble = 4'hF;
        endcase

    // The processor drives write data from half a cycle after AS; two clocks are enough.
    logic [1:0] as_q;
    always_ff @(posedge clk) as_q <= rst || cpu_as_n ? 2'b00 : {as_q[0], 1'b1};
    wire write = !cpu_as_n && !cpu_rw && as_q[1];

    always_ff @(posedge clk)
        if (rst) begin
            {done, on, set, quiet} <= '0; base <= '0;
        end else begin
            if (write && config_space)
                case (cpu_addr[7:1])
                    7'h24:   begin set <= 1'b1; base <= cpu_dout[31:28]; end   // 48: A23..A20
                    7'h26:   quiet <= 1'b1;                                    // 4C
                    default: ;
                endcase
            if (cpu_as_n && (set || quiet)) begin
                {set, quiet} <= '0; done <= 1'b1; on <= set;
            end
        end

    // Memory. -------------------------------------------------------------------------
    wire [3:0] into = cpu_addr[23:20] - base;
    wire ram_sel = on && into < (4'd1 << size);
    logic finished;
    always_comb begin
        case (cpu_siz)
            2'd1:    be = 4'b1000;
            2'd2:    be = 4'b1100;
            2'd3:    be = 4'b1110;
            default: be = 4'b1111;
        endcase
        be = be >> cpu_addr[1:0];
    end
    assign we = !cpu_rw;
    assign addr = {into[2:0], cpu_addr[19:2]};
    assign wdata = cpu_dout;
    always_ff @(posedge clk) begin
        if (rst || cpu_as_n) {req, finished} <= '0;
        else if (ack && req) {req, finished} <= 2'b01;
        else if (ram_sel && !finished && (cpu_rw || as_q[1])) req <= 1'b1;
    end

    assign exp_sel   = config_space || ram_sel;
    assign exp_ready = !ram_sel || finished;
    assign exp_rdata = ram_sel ? rdata : {2{nibble, 12'hFFF}};
endmodule
