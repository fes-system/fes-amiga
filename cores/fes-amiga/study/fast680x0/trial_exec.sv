// SPDX-License-Identifier: GPL-3.0-or-later
// The ALU, shifter and flags of EX, one clock; multiply and divide beside it.
module trial_alu import trial_pkg::*; (
    input  alu_t op, input logic [1:0] sz, input logic [31:0] a, b, input logic cond, x_in,
    output logic [31:0] r, output logic n, v, c, z_other, z_use
);
    logic sub; logic [32:0] s; logic [16:0] s16; logic [8:0] s8; logic [31:0] y;
    assign sub = op != A_ADD;
    wire [31:0] p = op == A_NEG ? 32'd0 : b;
    wire [31:0] q = op == A_NEG ? b : a;
    assign s = {1'b0, p} + {1'b0, sub ? ~q : q} + 33'(sub);
    assign s16 = {1'b0, p[15:0]} + {1'b0, sub ? ~q[15:0] : q[15:0]} + 17'(sub);
    assign s8 = {1'b0, p[7:0]} + {1'b0, sub ? ~q[7:0] : q[7:0]} + 9'(sub);
    // Shifts by up to 63. Right shifts and rotates use one funnel; left shifts go through it mirrored.
    logic [5:0] sh; logic left; logic [31:0] w, res, m; logic fill, sc; logic [32:0] t;
    function automatic logic [31:0] mirror(input logic [31:0] i); for (int k = 0; k < 32; k++) mirror[k] = i[31 - k]; endfunction
    logic [4:0] rot; logic [31:0] rotated, mask;
    always_comb begin
        sh = a[5:0]; left = op == A_LSL || op == A_ROL;
        fill = op == A_ASR && (sz == 0 ? b[7] : sz == 1 ? b[15] : b[31]);
        w = sz == 0 ? {{24{fill}}, b[7:0]} : sz == 1 ? {{16{fill}}, b[15:0]} : b;
        if (op == A_ROL || op == A_ROR) w = sz == 0 ? {4{b[7:0]}} : sz == 1 ? {2{b[15:0]}} : b;
        m = left ? mirror(w) : w;
        rot = sh[4:0];
        rotated = 32'({m, m} >> rot);
        mask = sh[5] ? 32'd0 : 32'hFFFFFFFF >> rot;
        if (op == A_ROL || op == A_ROR) mask = '1;
        res = (rotated & mask) | (fill ? ~mask : 32'd0);
        y = left ? mirror(res) : res;
        // The last bit out: for left shifts of short operands it is above the operand.
        t = {res, 1'b0};
        sc = 1'b0;
        if (sh != 0) begin
            if (op == A_ROL) sc = y[0];
            else if (op == A_ROR) sc = sz == 0 ? y[7] : sz == 1 ? y[15] : y[31];
            else if (op == A_LSL) sc = sz == 0 ? y[8] && sh <= 6'd8 : sz == 1 ? y[16] && sh <= 6'd16 : sh <= 6'd32 && b[5'(6'd32 - sh)];
            else sc = sh <= 6'd32 ? w[5'(sh - 6'd1)] : fill;
        end
    end
    logic [4:0] bit_n; assign bit_n = sz == 2'd2 ? a[4:0] : {2'b00, a[2:0]};
    always_comb begin
        v = 1'b0; c = 1'b0; z_other = 1'b0; z_use = 1'b0;
        case (op)
            A_ADD, A_SUB, A_CMP, A_NEG: begin
                r = s[31:0];
                case (sz)
                    2'd0: begin c = s8[8] ^ sub; v = (p[7] ^ q[7] ^ !sub) && (p[7] ^ s8[7]); end
                    2'd1: begin c = s16[16] ^ sub; v = (p[15] ^ q[15] ^ !sub) && (p[15] ^ s16[15]); end
                    default: begin c = s[32] ^ sub; v = (p[31] ^ q[31] ^ !sub) && (p[31] ^ s[31]); end
                endcase
            end
            A_DBCC: r = cond ? b : b - 32'd1;
            A_AND: r = a & b;
            A_OR:  r = a | b;
            A_EOR: r = a ^ b;
            A_NOT: r = ~b;
            A_EXTW: r = {b[31:16], {8{a[7]}}, a[7:0]};
            A_EXTL: r = 32'(signed'(a[15:0]));
            A_EXTBL: r = 32'(signed'(a[7:0]));
            A_SWAP: r = {a[15:0], a[31:16]};
            A_LSL, A_LSR, A_ASR, A_ROL, A_ROR: begin r = y; c = sc; end
            A_BTST: begin r = b; z_use = 1'b1; z_other = !b[bit_n]; end
            A_BCHG: begin r = b ^ (32'd1 << bit_n); z_use = 1'b1; z_other = !b[bit_n]; end
            A_BCLR: begin r = b & ~(32'd1 << bit_n); z_use = 1'b1; z_other = !b[bit_n]; end
            A_BSET: begin r = b | (32'd1 << bit_n); z_use = 1'b1; z_other = !b[bit_n]; end
            A_SCC: r = {32{cond}};
            default: r = a;
        endcase
        n = sz == 0 ? r[7] : sz == 1 ? r[15] : r[31];
        if (0) n = x_in;
    end
endmodule

module trial_muldiv import trial_pkg::*; (
    input logic clk, rst, start, input alu_t op, input logic [31:0] a, b,
    output logic done, output logic [31:0] r
);
    // Multiply: operands, two product registers. Divide: one bit per clock.
    logic signed [32:0] ma, mb; logic signed [65:0] p1, p2; logic [2:0] mv;
    logic [31:0] num, den, quo; logic [32:0] rem; logic [5:0] left; logic neg, dv, busy;
    logic [32:0] diff; assign diff = {rem[31:0], num[31]} - {1'b0, den};
    always_ff @(posedge clk) begin
        case (op)
            A_MULU: begin ma <= {17'd0, a[15:0]}; mb <= {17'd0, b[15:0]}; end
            A_MULS: begin ma <= 33'(signed'(a[15:0])); mb <= 33'(signed'(b[15:0])); end
            default: begin ma <= {1'b0, a}; mb <= {1'b0, b}; end
        endcase
        p1 <= ma * mb; p2 <= p1;
        mv <= {mv[1:0], start && op != A_DIVL};
        dv <= 1'b0;
        if (start && op == A_DIVL) begin
            num <= b[31] ? -b : b; den <= a[31] ? -a : a; neg <= a[31] ^ b[31]; rem <= '0; quo <= '0; left <= 6'd32; busy <= 1'b1;
        end else if (busy) begin
            left <= left - 6'd1; num <= {num[30:0], 1'b0}; quo <= {quo[30:0], !diff[32]};
            rem <= diff[32] ? {rem[31:0], num[31]} : diff;
            if (left == 6'd1) begin busy <= 1'b0; dv <= 1'b1; end
        end
        if (rst) begin mv <= '0; busy <= 1'b0; dv <= 1'b0; end
    end
    assign done = mv[2] || dv;
    assign r = dv ? (neg ? -quo : quo) : p2[31:0];
endmodule
