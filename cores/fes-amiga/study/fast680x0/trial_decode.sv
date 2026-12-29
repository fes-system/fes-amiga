// SPDX-License-Identifier: GPL-3.0-or-later
// One step of an instruction: the first word, three more, and which step this is.
module trial_decode import trial_pkg::*; (
    input  logic [15:0] w, input logic [15:0] x [3],
    input  logic [31:0] pc,
    input  logic [2:0]  len,
    input  logic        step,             // second micro-operation of two
    input  logic [15:0] mask, input logic [3:0] mreg,    // MOVEM
    output uop_t        u,
    output logic        more,             // another step follows
    output logic        movem,
    output logic [31:0] target, output logic direct,
    output logic        bad
);
    logic [5:0] ea; logic [1:0] sz; logic [2:0] dn; logic [31:0] imm32;
    logic [15:0] e0, e1, bd1; logic isimm; logic [1:0] xo;
    assign ea = w[5:0]; assign dn = w[11:9];
    assign imm32 = {x[0], x[1]};
    logic [2:0] sbytes;
    // Effective address from the words at xo.
    task automatic address(input logic [5:0] m, input logic [1:0] o);
        logic [15:0] p, q, r;
        p = o == 2'd0 ? x[0] : o == 2'd1 ? x[1] : x[2];
        q = o == 2'd0 ? x[1] : x[2];
        r = x[2];
        u.base = m[2:0]; u.ua = m[2:0]; u.inc = (u.sz == 2'd0 && m[2:0] != 3'd7) ? 3'd1 : u.sz == 2'd2 ? 3'd4 : 3'd2;
        case (m[5:3])
            3'd2: u.bv = 1'b1;
            3'd3: begin u.bv = 1'b1; u.upd = 1'b1; u.post = 1'b1; end
            3'd4: begin u.bv = 1'b1; u.upd = 1'b1; u.disp = -32'(u.inc); end
            3'd5: begin u.bv = 1'b1; u.disp = 32'(signed'(p)); end
            3'd6, 3'd7:
                if (m[5:3] == 3'd6 || m[2:0] == 3'd3) begin
                    u.bv = m[5:3] == 3'd6; u.pcrel = m[5:3] == 3'd7;
                    u.xv = 1'b1; u.idx = p[15:12]; u.xw = !p[11]; u.scale = p[10:9]; u.disp = 32'(signed'(p[7:0]));
                    if (p[8]) begin
                        if (p[7]) begin u.bv = 1'b0; u.pcrel = 1'b0; end
                        if (p[6]) u.xv = 1'b0;
                        u.disp = p[5:4] == 2'd1 ? 32'd0 : p[5:4] == 2'd2 ? 32'(signed'(q)) : {q, r};
                        if (p[2:0] != 0 || (p[5:4] == 2'd3 && o != 2'd0)) bad = 1'b1;
                    end
                    if (u.pcrel) u.disp = u.disp + pc + 32'd2 + {29'd0, o, 1'b0};
                end else case (m[2:0])
                    3'd0: u.disp = 32'(signed'(p));
                    3'd1: u.disp = {p, q};
                    3'd2: u.disp = 32'(signed'(p)) + pc + 32'd2 + {29'd0, o, 1'b0};
                    default: bad = 1'b1;
                endcase
            default: bad = 1'b1;
        endcase
    endtask
    // An operand that is read: from a register, the instruction or memory.
    task automatic source(input logic [5:0] m, input logic [1:0] o);
        if (m[5:4] == 2'd0) begin u.a = S_REG; u.ra = {1'b0, m[3:0]}; end
        else if (m == 6'o74) begin
            u.a = S_IMM; u.imm = u.sz == 2'd2 ? (o == 2'd0 ? imm32 : {x[1], x[2]}) : 32'(signed'(o == 2'd0 ? x[0] : x[1]));
        end else begin u.a = S_MEM; u.ld = 1'b1; address(m, o); end
    endtask
    // A data-alterable destination that is read and written.
    task automatic modify(input logic [5:0] m, input logic [1:0] o, input logic keep);
        if (m[5:4] == 2'd0) begin u.b = S_REG; u.rb = {1'b0, m[3:0]}; u.wr = !keep; u.rd = {1'b0, m[3:0]}; end
        else begin u.b = S_MEM; u.ld = 1'b1; u.st = !keep; address(m, o); end
    endtask
    task automatic early(input logic [2:0] a);                       // the address adder's result goes into An
        u.upd = 1'b1; u.post = 1'b0; u.ua = a; u.ld = 1'b0; u.st = 1'b0; u.wr = 1'b0; u.fl = 1'b0;
    endtask
    logic [31:0] fall;
    assign fall = pc + {28'd0, len, 1'b0};
    logic [1:0] sw;
    always_comb begin
        u = '0; more = 1'b0; movem = 1'b0; bad = 1'b0; direct = 1'b0; target = pc + 32'd2 + 32'(signed'(w[7:0]));
        sz = w[7:6]; u.sz = sz; u.fl = 1'b1; sw = ea_words(ea, w[13:12] == 2'd2);
        case (w[15:12])
            4'h0:
                if (w[8] || w[11:8] == 4'h8) begin                     // bit operations
                    u.sz = ea[5:3] == 0 ? 2'd2 : 2'd0; u.op = alu_t'(5'(A_BTST) + 5'(w[7:6]));
                    if (w[8]) begin u.a = S_REG; u.ra = {2'b00, dn}; end else begin u.a = S_IMM; u.imm = 32'(x[0]); end
                    modify(ea, {1'b0, !w[8]}, w[7:6] == 0);
                end else begin
                    case (w[11:9]) 3'd0: u.op = A_OR; 3'd1: u.op = A_AND; 3'd2: u.op = A_SUB; 3'd3: u.op = A_ADD; 3'd5: u.op = A_EOR; 3'd6: u.op = A_CMP; default: bad = 1'b1; endcase
                    u.flx = w[11:9] == 3'd2 || w[11:9] == 3'd3;
                    if (sz == 2'd2 && ea[5:3] >= 3'd5 && ea_words(ea, 1'b0) == 2'd2 && !step) begin     // TMP takes the immediate
                        more = 1'b1; u.op = A_MOVE; u.fl = 1'b0; u.flx = 1'b0; u.a = S_IMM; u.imm = imm32; u.wr = 1'b1; u.rd = TMP; u.wl = 1'b1;
                    end else begin
                        u.a = S_IMM; u.imm = sz == 2'd2 ? imm32 : 32'(signed'(x[0]));
                        if (step) begin u.a = S_REG; u.ra = TMP; end
                        modify(ea, step ? 2'd0 : sz == 2'd2 ? 2'd2 : 2'd1, w[11:9] == 3'd6);
                    end
                end
            4'h1, 4'h2, 4'h3: begin
                u.sz = w[13:12] == 2'd1 ? 2'd0 : w[13:12] == 2'd3 ? 2'd1 : 2'd2; u.op = A_MOVE;
                if (w[8:6] <= 3'd1) begin
                    source(ea, 2'd0); u.wr = 1'b1; u.rd = {1'b0, w[6], dn}; u.b = S_REG; u.rb = u.rd;
                    if (w[6]) begin
                        u.fl = 1'b0; u.asx = 1'b1; u.wl = 1'b1;
                        if (ea == 6'o74) begin u.disp = u.imm; early(dn); end                               // MOVEA #
                        else if (ea[5:4] == 0 && u.sz == 2'd2) begin                                         // MOVEA.L Rn
                            u.xv = 1'b1; u.idx = ea[3:0]; early(dn);
                        end
                    end
                end else if (!step && (ea[5:4] != 0 && ea != 6'o74 || 3'(sw) + 3'(ea_words({w[8:6], dn}, 1'b0)) > 3'd3)) begin
                    more = 1'b1; source(ea, 2'd0); u.fl = 1'b0; u.wr = 1'b1; u.rd = TMP; u.wl = 1'b1;
                end else begin
                    if (step) begin u.a = S_REG; u.ra = TMP; address({w[8:6], dn}, 2'd0); end
                    else begin source(ea, 2'd0); address({w[8:6], dn}, sw); end
                    u.st = 1'b1;
                end
            end
            4'h4:
                casez (w[11:0])
                    12'b???1_11??_????: begin                          // LEA
                        u.sz = 2'd2; address(ea, 2'd0); early(dn);
                        if (ea[5:3] == 3'd0) bad = 1'b1;
                        if (dn == 3'd4 && ea[5:3] == 3'd0) begin bad = 1'b0; u = '0; u.fl = 1'b1; u.sz = 2'd2; u.op = A_EXTBL; u.a = S_REG; u.ra = {2'b00, ea[2:0]}; u.wr = 1'b1; u.rd = u.ra; u.wl = 1'b1; end
                    end
                    12'b0010_????_????: begin u.op = A_MOVE; u.a = S_IMM; u.flx = 1'b0; modify(ea, 2'd0, 1'b0); u.ld = 1'b0; end      // CLR
                    12'b0100_????_????: begin u.op = A_NEG; u.flx = 1'b1; modify(ea, 2'd0, 1'b0); end
                    12'b0110_????_????: begin u.op = A_NOT; modify(ea, 2'd0, 1'b0); end
                    12'b1010_????_????: begin u.op = A_MOVE; source(ea, 2'd0); u.asx = u.sz != 2'd2 && ea[5:3] == 3'd1; end          // TST
                    12'b1000_0100_0???: begin u.op = A_SWAP; u.sz = 2'd2; u.a = S_REG; u.ra = {2'b00, ea[2:0]}; u.wr = 1'b1; u.rd = u.ra; u.wl = 1'b1; end
                    12'b1000_1?00_0???: begin u.op = w[6] ? A_EXTL : A_EXTW; u.sz = w[6] ? 2'd2 : 2'd1; u.a = S_REG; u.ra = {2'b00, ea[2:0]}; u.b = S_REG; u.rb = u.ra; u.wr = 1'b1; u.rd = u.ra; end
                    12'b1000_01??_????: begin                          // PEA
                        u.sz = 2'd2; u.fl = 1'b0; u.op = A_MOVE;
                        if (!step) begin more = 1'b1; address(ea, 2'd0); u.upd = 1'b0; u.a = S_AG; u.wr = 1'b1; u.rd = TMP; u.wl = 1'b1; end
                        else begin u.a = S_REG; u.ra = TMP; address(6'o47, 2'd0); u.st = 1'b1; end
                    end
                    12'b1?00_1???_????: begin                          // MOVEM
                        u.sz = w[6] ? 2'd2 : 2'd1; u.fl = 1'b0; u.op = A_MOVE; movem = 1'b1; address(ea, 2'd1);
                        if (w[10]) begin u.ld = 1'b1; u.a = S_MEM; u.asx = 1'b1; u.wr = 1'b1; u.wl = 1'b1; u.rd = {1'b0, mreg}; end
                        else begin u.st = 1'b1; u.a = S_REG; u.ra = {1'b0, ea[5:3] == 3'd4 ? ~mreg : mreg}; end
                        if (ea[5:3] > 3'd4) bad = 1'b1;
                    end
                    12'b1100_0???_????: begin                          // MULx.L, DIVx.L with a 32-bit result
                        u.sz = 2'd2; u.op = w[6] ? A_DIVL : x[0][11] ? A_MULLS : A_MULL; source(ea, 2'd1); u.b = S_REG; u.rb = {2'b00, x[0][14:12]}; u.wr = 1'b1; u.rd = u.rb; u.wl = 1'b1;
                        if (x[0][10] || (w[6] && (!x[0][11] || x[0][2:0] != x[0][14:12]))) bad = 1'b1;
                    end
                    12'b1110_0101_0???: begin                          // LINK.W
                        u.sz = 2'd2; u.fl = 1'b0; u.op = A_MOVE;
                        if (!step) begin more = 1'b1; u.a = S_REG; u.ra = {2'b01, ea[2:0]}; address(6'o47, 2'd0); u.st = 1'b1; end
                        else bad = 1'b1;
                    end
                    12'b1110_0111_0101: begin u.sz = 2'd2; u.fl = 1'b0; address(6'o37, 2'd0); u.ld = 1'b1; u.a = S_MEM; u.br = B_IND; u.ret = 1'b1; end
                    12'b1110_0111_0001, 12'b1110_0111_101?: u.fl = 1'b0;      // NOP, MOVEC
                    12'b1110_1???_????: begin                          // JSR, JMP
                        u.sz = 2'd2; u.fl = 1'b0; u.op = A_MOVE;
                        direct = ea == 6'o70 || ea == 6'o71 || ea == 6'o72;
                        address(ea, 2'd0); target = u.disp;
                        if (direct) begin
                            u.br = B_ALWAYS; u.disp = '0;
                            if (!w[6]) begin u.call = 1'b1; u.a = S_IMM; u.imm = fall; address(6'o47, 2'd0); u.st = 1'b1; end
                        end else if (w[6]) begin u.br = B_IND; u.a = S_AG; end
                        else if (!step) begin more = 1'b1; u.a = S_AG; u.wr = 1'b1; u.rd = TMP; u.wl = 1'b1; end
                        else begin                                      // the target from TMP, the return address to the stack
                            u.bv = 1'b0; u.pcrel = 1'b0; u.xv = 1'b0; u.br = B_IND; u.call = 1'b1; u.b = S_IMM; u.imm = fall; u.a = S_REG; u.ra = TMP; address(6'o47, 2'd0); u.st = 1'b1;
                        end
                    end
                    default: bad = 1'b1;
                endcase
            4'h5:
                if (sz == 2'd3) begin
                    if (ea[5:3] == 3'd1) begin                         // DBcc
                        u.sz = 2'd1; u.op = A_DBCC; u.fl = 1'b0; u.b = S_REG; u.rb = {2'b00, ea[2:0]}; u.wr = 1'b1; u.rd = u.rb; u.br = B_DBCC; u.cc = w[11:8];
                        target = pc + 32'd2 + 32'(signed'(x[0]));
                    end else begin u.sz = 2'd0; u.op = A_SCC; u.fl = 1'b0; u.cc = w[11:8]; modify(ea, 2'd0, 1'b0); u.ld = 1'b0; end
                end else begin
                    u.op = w[8] ? A_SUB : A_ADD; u.flx = 1'b1; u.a = S_IMM; u.imm = {28'd0, dn == 0, dn};
                    if (ea[5:3] == 3'd1) begin
                        u.flx = 1'b0; u.bv = 1'b1; u.base = ea[2:0]; u.disp = w[8] ? -u.imm : u.imm; early(ea[2:0]);
                    end else modify(ea, 2'd0, 1'b0);
                end
            4'h6: begin
                u.fl = 1'b0; u.cc = w[11:8]; u.br = w[11:8] <= 4'd1 ? B_ALWAYS : B_COND; direct = w[11:8] <= 4'd1;
                if (w[7:0] == 8'h00) target = pc + 32'd2 + 32'(signed'(x[0]));
                if (w[7:0] == 8'hFF) target = pc + 32'd2 + imm32;
                if (w[11:8] == 4'd1) begin u.sz = 2'd2; u.op = A_MOVE; u.call = 1'b1; u.a = S_IMM; u.imm = fall; address(6'o47, 2'd0); u.st = 1'b1; end
            end
            4'h7: begin u.sz = 2'd2; u.op = A_MOVE; u.a = S_IMM; u.imm = 32'(signed'(w[7:0])); u.wr = 1'b1; u.rd = {2'b00, dn}; u.wl = 1'b1; end
            4'h8, 4'h9, 4'hB, 4'hC, 4'hD: begin
                case (w[15:12]) 4'h8: u.op = A_OR; 4'h9: u.op = A_SUB; 4'hC: u.op = A_AND; 4'hD: u.op = A_ADD; default: u.op = w[8] ? A_EOR : A_CMP; endcase
                u.flx = w[15:12] == 4'h9 || w[15:12] == 4'hD;
                if (sz == 2'd3) begin
                    u.sz = w[8] ? 2'd2 : 2'd1; u.flx = 1'b0;
                    if (w[15:12] == 4'hC) begin
                        u.sz = 2'd1; u.op = w[8] ? A_MULS : A_MULU; source(ea, 2'd0); u.b = S_REG; u.rb = {2'b00, dn}; u.wr = 1'b1; u.rd = u.rb; u.wl = 1'b1;
                    end else if (w[15:12] == 4'h8) bad = 1'b1;           // DIV.W
                    else begin                                         // ADDA, SUBA, CMPA
                        source(ea, 2'd0); u.asx = 1'b1; u.b = S_REG; u.rb = {2'b01, dn}; u.rd = u.rb; u.wl = 1'b1;
                        if (w[15:12] == 4'hB) u.op = A_CMP;
                        else begin
                            u.fl = 1'b0; u.wr = 1'b1;
                            if (ea == 6'o74) begin u.bv = 1'b1; u.base = dn; u.disp = w[15:12] == 4'h9 ? -u.imm : u.imm; early(dn); end
                            else if (ea[5:4] == 0 && w[15:12] == 4'hD) begin
                                u.bv = 1'b1; u.base = dn; u.xv = 1'b1; u.idx = ea[3:0]; u.xw = !w[8]; early(dn);
                            end
                        end
                    end
                end else if (w[8] && w[15:12] != 4'hB && ea[5:4] == 0 || w[8] && w[15:12] == 4'hB && ea[5:3] == 3'd1) bad = 1'b1;  // ADDX, EXG, CMPM...
                else if (w[8]) begin u.a = S_REG; u.ra = {2'b00, dn}; modify(ea, 2'd0, 1'b0); end
                else begin source(ea, 2'd0); u.b = S_REG; u.rb = {2'b00, dn}; u.wr = u.op != A_CMP; u.rd = u.rb; end
            end
            4'hE: begin
                u.flx = 1'b1;
                case ({w[4:3], w[8]}) 3'b000: u.op = A_ASR; 3'b001, 3'b011: u.op = A_LSL; 3'b010: u.op = A_LSR; 3'b110: begin u.op = A_ROR; u.flx = 1'b0; end 3'b111: begin u.op = A_ROL; u.flx = 1'b0; end default: bad = 1'b1; endcase
                if (sz == 2'd3) bad = 1'b1;
                u.b = S_REG; u.rb = {2'b00, ea[2:0]}; u.wr = 1'b1; u.rd = u.rb;
                if (w[5]) begin u.a = S_REG; u.ra = {2'b00, dn}; end else begin u.a = S_IMM; u.imm = {28'd0, dn == 0, dn}; end
            end
            default: bad = 1'b1;
        endcase
        // A register's word as an address: sign-extend it first.
        if (u.asx && u.wl && u.a == S_REG && u.sz == 2'd1) begin
            if (!step) begin
                more = 1'b1; u.op = A_EXTL; u.fl = 1'b0; u.sz = 2'd2; u.wr = 1'b1; u.rd = TMP; u.b = S_REG; u.asx = 1'b0;
            end else u.ra = TMP;
        end
        // TRAP and what the trial leaves out stop it.
        if (bad) begin u = '0; u.halt = 1'b1; more = 1'b0; movem = 1'b0; direct = 1'b0; end
    end
endmodule
