// SPDX-License-Identifier: GPL-3.0-or-later
// A trial 680x0 pipeline for measuring what clock and how many clocks per instruction the DE25 allows.
// It runs compiled user code. There are no exceptions, no supervisor state and no MMU.
//
//   A B C   fetch (trial_front)          ID  one instruction or step to a micro-operation
//   RR      registers for the address    AG  address adder; An changes here
//   M1      data cache and tags          M2  way, alignment, operands
//   EX      ALU, branches                W   registers, stores; a wrong branch restarts fetch
module trial_core import trial_pkg::*; #(parameter bit PREDICT = 1'b1,
    parameter int BYPASS = 0)                // to addresses: 0 registers only; 1 also the ALU's result; 2 also a load's as it arrives
    (
    input  logic         clk, rst,
    output logic         i_req, output logic [31:5] i_addr, input logic i_ack, i_valid, input logic [63:0] i_data,
    output logic         d_req, d_we, output logic [31:5] d_addr, output logic [255:0] d_wdata, input logic d_ack, d_valid, input logic [63:0] d_data,
    output logic         io_we, output logic [31:0] io_addr, io_data,
    output logic         retired, halted, output logic [7:0] events
);
    typedef struct packed {logic v; uop_t u; logic last; logic [31:1] fall, tgt; logic ptaken, pmark, tbad; logic [1:0] pctr;} pipe_t;
    pipe_t d, a, m, n, x, w;
    logic xhold, mhold, mconf, rrstall, flush;
    wire hold_m = xhold || mhold;            // M2 and before stand still
    wire hold_a = hold_m || mconf;           // M1 and before
    wire hold_d = hold_a || rrstall;

    // ID ------------------------------------------------------------------------------------
    logic win_v; logic [15:0] head, win_x [5], ext [3]; logic [3:0] pre; logic [5:0] win_mark; logic [2:0] mark_at; logic [31:1] mark_target;
    logic [1:0] mark_ctr; logic mark_taken, take, take_mark, skip, redo; logic [2:0] win_len; logic [1:0] skip_n;
    logic redirect, restore, ras_push; logic [31:1] redirect_pc, ras_ret; logic [2:0] rp_c, rp_next;
    logic learn; logic [31:1] learn_pc, learn_target; logic [1:0] learn_kind, learn_ctr;
    trial_front #(.PREDICT(PREDICT)) front (.clk, .rst, .redirect, .redirect_pc, .restore, .ras_restore(rp_next), .ras_push, .ras_ret, .win_v, .win_op(head), .win_x, .win_pre(pre), .win_len, .win_mark,
        .mark_target, .mark_ctr, .mark_taken, .drop(take), .skip, .skip_n, .redo, .redo_len(len), .take_mark,
        .learn, .learn_pc, .learn_target, .learn_kind, .learn_ctr, .mreq(i_req), .maddr(i_addr), .mack(i_ack), .mvalid(i_valid), .mdata(i_data));
    logic [31:1] pc; logic step, early, kill; logic [2:0] len; logic [15:0] mask; logic first_m; logic [5:0] mdisp;
    logic more, movem, direct, bad; logic [31:0] target; uop_t du; logic [3:0] mreg; logic [15:0] mleft;
    // An index word of the long kind adds the base displacement's words.
    logic [15:0] ixw; logic [1:0] ixp, adj, adj_q;
    wire src_ix = head[5:3] == 3'd6 || head[5:0] == 6'o73;
    always_comb begin
        ixp = 2'd0;
        if (head[15:12] == 4'h0) ixp = head[8] ? 2'd0 : head[11:8] == 4'h8 || head[7:6] != 2'd2 ? 2'd1 : 2'd2;
        else if (head[15:14] == 2'd0 && !(head[5:3] == 3'd6 || head[5:0] == 6'o73)) ixp = ea_words(head[5:0], head[13:12] == 2'd2);
        else if (head[15:8] == 8'h4C) ixp = 2'd1;
        ixw = ext[ixp];
        adj = step ? adj_q : pre[3] && ixw[8] ? (ixw[5:4] == 2'd3 ? 2'd2 : 2'(ixw[5:4] == 2'd2)) : 2'd0;
        len = pre[2:0] + 3'(adj);
    end
    always_ff @(posedge clk) if (!step) adj_q <= adj;
    for (genvar k = 0; k < 3; k++) assign ext[k] = win_x[k];
    // The window was read for a short index word: read it again.
    wire wrong_len = win_v && !step && len != win_len;
    assign redo = wrong_len && !flush && !early && !kill;
    always_comb begin
        mleft = first_m ? ext[0] : mask; mreg = 4'd0;
        for (int i = 15; i >= 0; i--) if (mleft[i]) mreg = 4'(i);
    end
    wire [15:0] mnext = mleft & (mleft - 16'd1);
    trial_decode dec (.w(head), .x(ext), .pc({pc, 1'b0}), .len(win_len), .step, .mask(mleft), .mreg, .u(du), .more, .movem, .target, .direct, .bad);
    wire have = win_v && !early && !kill && !wrong_len;
    logic mark_in;
    always_comb begin
        mark_in = 1'b0; mark_at = 3'd0;
        for (int k = 5; k >= 0; k--) if (win_mark[k] && 3'(k) < win_len) begin mark_in = 1'b1; mark_at = 3'(k); end
    end
    wire is_br = head[15:12] == 4'h6 || head == 16'h4E75 || head[15:7] == 9'b0100_1110_1 || (head[15:12] == 4'h5 && head[7:3] == 5'b11001);
    wire mark_ok = mark_in && mark_at == win_len - 3'd1 && is_br;
    wire bogus = have && mark_in && mark_taken && !mark_ok && !step && first_m;
    wire issue = have && !hold_d && !flush && !bogus;
    wire final_step = !more && !(movem && mnext != 0);
    assign take = issue && final_step; assign take_mark = take && mark_in;
    assign skip = issue && more;
    assign skip_n = head[15:12] == 4'h0 ? 2'd2 : head[15:14] == 2'd0 ? ea_words(head[5:0], head[13:12] == 2'd2) + (src_ix ? adj : 2'd0) : 2'd0;
    logic [31:1] kill_pc;
    always_ff @(posedge clk) begin
        if (!hold_d) begin
            d.v <= issue; d.u <= du; d.last <= final_step;
            if (movem && head[5:3] == 3'd2) d.u.disp <= {26'd0, mdisp};
            d.fall <= pc + 31'(win_len); d.tgt <= du.br == B_IND ? mark_target : target[31:1];
            d.ptaken <= mark_ok && mark_taken; d.pmark <= mark_ok; d.pctr <= mark_ctr; d.tbad <= mark_target != target[31:1];
        end
        early <= 1'b0; kill <= kill && !flush && learn_busy;
        if (issue) begin
            step <= more; first_m <= final_step; mask <= mnext; mdisp <= final_step ? 6'd0 : mdisp + (head[6] ? 6'd4 : 6'd2);
            if (final_step) begin
                pc <= mark_ok && mark_taken ? mark_target : pc + 31'(win_len);
                if (direct && !(mark_ok && mark_taken)) early <= 1'b1;             // fetch goes on at the target
            end
        end
        if (early && !flush) pc <= d_tgt_q;
        if (bogus && !hold_d && !flush) begin kill <= 1'b1; kill_pc <= pc + 31'(mark_at); end
        if (flush) begin pc <= w_pc; step <= 1'b0; first_m <= 1'b1; mdisp <= '0; d.v <= 1'b0; early <= 1'b0; end
        if (rst) begin pc <= 31'h03800000; step <= 1'b0; first_m <= 1'b1; mdisp <= '0; d.v <= 1'b0; early <= 1'b0; kill <= 1'b0; end
    end
    // A direct branch that nobody predicted: the target is known one clock after ID, whatever RR does.
    logic [31:1] d_tgt_q, d_fall_q; logic d_call_q;
    always_ff @(posedge clk) if (issue) begin d_tgt_q <= target[31:1]; d_fall_q <= pc + 31'(win_len); d_call_q <= du.call; end
    logic [31:1] w_pc;
    logic learn_busy;
    wire killing = kill && !learn_busy && !flush;
    assign redirect = flush || early || killing;
    assign redirect_pc = flush ? w_pc : early ? d_tgt_q : pc;
    assign restore = flush; assign ras_push = flush ? w.u.call : early && d_call_q; assign ras_ret = flush ? w.fall : d_fall_q;

    // RR ------------------------------------------------------------------------------------
    logic [31:0] fa [8], gr [17];            // An as AG sees it; all registers as retired
    logic [31:0] ag_upd, x_res, w_res, w_upd, x_a, x_b; logic x_plain;
    logic [31:0] base_v, idx_v; logic base_s, idx_s, ua_s;
    function automatic logic late(input pipe_t p, input logic [4:0] r); late = p.v && p.u.wr && p.u.rd == r; endfunction
    function automatic logic [31:0] pick(input logic [4:0] r);
        if (a.v && a.u.upd && r[3] && a.u.ua == r[2:0]) pick = ag_upd;
        else if (BYPASS >= 2 && late(n, r)) pick = n_load;
        else if (late(x, r)) pick = BYPASS >= 1 && !x_plain ? x_res : x_a;
        else if (late(w, r)) pick = w_res;
        else pick = r[3] ? fa[r[2:0]] : gr[r];
    endfunction
    function automatic logic wait_for(input logic [4:0] r);
        wait_for = late(a, r) || late(m, r) || (late(n, r) && !(BYPASS >= 2 && n_plain)) || (late(x, r) && !x_plain && BYPASS == 0);
    endfunction
    assign base_v = d.u.pcrel || !d.u.bv ? 32'd0 : pick({2'b01, d.u.base});
    assign idx_v = pick({1'b0, d.u.idx});
    assign base_s = d.u.bv && wait_for({2'b01, d.u.base}); assign idx_s = d.u.xv && wait_for({1'b0, d.u.idx}); assign ua_s = d.u.upd && wait_for({2'b01, d.u.ua});
    assign rrstall = d.v && (base_s || idx_s || ua_s);
    logic [31:0] a_base, a_idx;
    always_ff @(posedge clk) begin
        if (!hold_a) begin
            a <= d; a.v <= d.v && !rrstall;
            a_base <= base_v; a_idx <= !d.u.xv ? 32'd0 : (d.u.xw ? 32'(signed'(idx_v[15:0])) : idx_v) << d.u.scale;
        end
        if (flush || rst) a.v <= 1'b0;
    end

    // AG ------------------------------------------------------------------------------------
    logic [31:0] sum; logic [11:0] sum4;
    assign sum = a_base + a_idx + a.u.disp;
    assign sum4 = a_base[11:0] + a_idx[11:0] + a.u.disp[11:0] + 12'd4;
    assign ag_upd = a.u.post ? a_base + 32'(a.u.inc) : sum;
    logic reload_fa;
    always_ff @(posedge clk) begin
        if (w.v && w.u.wr && w.u.rd[4:3] == 2'b01 && !xhold) fa[w.u.rd[2:0]] <= w_res;
        if (a.v && a.u.upd && !hold_a) fa[a.u.ua] <= ag_upd;
        reload_fa <= flush;
        if (reload_fa) for (int i = 0; i < 8; i++) fa[i] <= gr[8 + i];
    end

    // M1 ------------------------------------------------------------------------------------
    typedef struct packed {logic [31:0] addr; logic [11:3] ei, oi; logic [7:0] be; logic io;} loc_t;
    loc_t ml, nl, xl, wl, yl; logic [31:0] m_upd, n_upd, x_upd; logic y_st; logic [1:0] y_sz; logic [31:0] y_res, z_res;
    function automatic logic [7:0] lanes(input logic [2:0] at, input logic [1:0] sz);
        logic [15:0] t; t = {sz == 2'd0 ? 8'h80 : sz == 2'd1 ? 8'hC0 : 8'hF0, 8'd0} >> at; lanes = t[15:8] | t[7:0];
    endfunction
    always_ff @(posedge clk) begin
        if (!hold_a) begin
            m <= a; if (a.u.a == S_AG) m.u.imm <= sum;
            ml <= '{addr: a.u.post ? a_base : sum, ei: a.u.post ? 9'((12'(a_base[11:0]) + 12'd4) >> 3) : sum4[11:3], oi: a.u.post ? a_base[11:3] : sum[11:3],
                be: lanes(a.u.post ? a_base[2:0] : sum[2:0], a.u.sz), io: (a.u.post ? a_base[31:24] : sum[31:24]) == 8'd0};
            m_upd <= ag_upd;
        end
        if (flush || rst) m.v <= 1'b0;
    end
    // Cache arrays. ei and oi: the rows of the even and the odd long word.
    logic [8:0] re, ro; logic [6:0] rt; logic [63:0] dq [4]; logic [20:0] tq [4]; logic [3:0] mhit;
    logic [3:0] cwe; logic [8:0] cwei, cwoi; logic [7:0] cbe; logic [63:0] cwd; logic [3:0] twe; logic [20:0] twd;
    logic fsm_rd; logic [8:0] fsm_row; logic [31:5] fill_line; logic [1:0] victim; logic [6:0] vset;
    wire [31:0] ag_at = a.u.post ? a_base : sum;
    wire [11:0] ag_at4 = a.u.post ? a_base[11:0] + 12'd4 : sum4;
    assign re = fsm_rd ? fsm_row : hold_a ? ml.ei : ag_at4[11:3];
    assign ro = fsm_rd ? fsm_row : hold_a ? ml.oi : ag_at[11:3];
    assign rt = fsm_rd ? fsm_row[8:2] : ro[8:2];
    logic [3:0] dirty_q; logic [3:0] dwe; logic dwd; logic [6:0] dwa;
    for (genvar i = 0; i < 4; i++) begin : g
        for (genvar k = 0; k < 4; k++) begin : lane
            trial_ram #(9, 8) even (.clk, .we(cwe[i] && cbe[7 - k]), .wa(cwei), .wd(cwd[63 - 8 * k -: 8]), .ra(re), .q(dq[i][63 - 8 * k -: 8]));
            trial_ram #(9, 8) odd  (.clk, .we(cwe[i] && cbe[3 - k]), .wa(cwoi), .wd(cwd[31 - 8 * k -: 8]), .ra(ro), .q(dq[i][31 - 8 * k -: 8]));
        end
        trial_ram #(7, 21) tags (.clk, .we(twe[i]), .wa(fill_line[11:5]), .wd(twd), .ra(rt), .q(tq[i]));
        trial_ram #(7, 1) dirt (.clk, .we(dwe[i]), .wa(dwa), .wd(dwd), .ra(vset), .q(dirty_q[i]));
        assign mhit[i] = tq[i] == {1'b1, ml.addr[31:12]};
    end
    // Older stores that touch the same bytes: the youngest gives its data if it is the same operand; else wait.
    typedef enum logic [2:0] {F_FILE, F_XRES, F_WRES, F_YRES, F_ZRES, F_XUPD, F_WUPD, F_MEM} fwd_t;
    function automatic logic meets(input loc_t p, q); meets = !p.io && !q.io && ((p.ei == q.ei && (p.be[7:4] & q.be[7:4]) != 0) || (p.oi == q.oi && (p.be[3:0] & q.be[3:0]) != 0)); endfunction
    logic [3:0] mt, me; fwd_t msf, mfa, mfb; logic msfwd;
    always_comb begin
        mt = {n.v && n.u.st && meets(ml, nl), x.v && x.u.st && meets(ml, xl), w.v && w.u.st && meets(ml, wl), y_st && meets(ml, yl)};
        me = {nl.addr == ml.addr && n.u.sz == m.u.sz, xl.addr == ml.addr && x.u.sz == m.u.sz, wl.addr == ml.addr && w.u.sz == m.u.sz, yl.addr == ml.addr && y_sz == m.u.sz};
        msf = mt[3] ? F_XRES : mt[2] ? F_WRES : mt[1] ? F_YRES : F_ZRES;
        msfwd = mt != 0;
        mconf = m.v && m.u.ld && (mt[3] ? !me[3] : mt[2] ? !me[2] : mt[1] ? !me[1] : mt[0] && !me[0]) && !hold_m;
    end
    function automatic fwd_t from(input logic [4:0] r);
        if (n.v && n.u.wr && n.u.rd == r) from = F_XRES;
        else if (n.v && n.u.upd && r[4:3] == 2'b01 && n.u.ua == r[2:0]) from = F_XUPD;
        else if (x.v && x.u.wr && x.u.rd == r) from = F_WRES;
        else if (x.v && x.u.upd && r[4:3] == 2'b01 && x.u.ua == r[2:0]) from = F_WUPD;
        else from = F_FILE;
    endfunction
    assign mfa = from(m.u.ra); assign mfb = from(m.u.rb);

    // M2 ------------------------------------------------------------------------------------
    logic [3:0] n_hit; logic [63:0] n_q [4]; fwd_t nfa, nfb, nsf; logic n_sf, n_filled, n_latched; logic [31:0] n_la, n_lb, n_ls; logic [31:0] sfx; logic [2:0] n_lane [4]; logic [3:0] n_keep; logic n_sx;
    always_ff @(posedge clk) begin
        if (!hold_m) begin
            n <= m; n.v <= m.v && !mconf; nl <= ml; n_upd <= m_upd; n_hit <= mhit; for (int i = 0; i < 4; i++) n_q[i] <= dq[i];
            for (int j = 0; j < 4; j++) n_lane[j] <= ml.addr[2:0] + 3'(m.u.sz == 2'd2 ? 3 - j : m.u.sz == 2'd1 ? 1 - j : 0);
            n_keep <= m.u.sz == 2'd2 ? 4'hF : m.u.sz == 2'd1 ? 4'h3 : 4'h1; n_sx <= m.u.asx && m.u.sz == 2'd1;
            nfa <= mfa; nfb <= mfb; nsf <= msf; n_sf <= msfwd; n_filled <= 1'b0; n_latched <= 1'b0;
        end else if (!xhold && !n_latched) begin n_latched <= 1'b1; n_la <= opa_r; n_lb <= opb_r; n_ls <= sfv; end
        if (d_valid) for (int i = 0; i < 4; i++) begin
            if (got[1:0] == nl.ei[4:3]) n_q[i][63:32] <= d_data[63:32];
            if (got[1:0] == nl.oi[4:3]) n_q[i][31:0] <= d_data[31:0];
        end
        if (fill_done) begin n_filled <= 1'b1; n_hit <= 4'b0001 << victim; end
        if (flush || rst) n.v <= 1'b0;
    end
    wire n_need = n.v && (n.u.ld || n.u.st) && !nl.io;
    wire n_miss = n_need && n_hit == 0 && !n_filled;
    logic [63:0] n_line; logic [31:0] n_raw, n_load, opa_r, opb_r, sfv;
    function automatic logic [31:0] fv(input fwd_t f, input logic [4:0] r);
        case (f)
            F_XRES: fv = x_res; F_WRES: fv = w_res; F_YRES: fv = y_res; F_ZRES: fv = z_res; F_XUPD: fv = x_upd; F_WUPD: fv = w_upd;
            default: fv = gr[r];
        endcase
    endfunction
    always_comb begin
        n_line = '0; for (int i = 0; i < 4; i++) if (n_hit[i]) n_line |= n_q[i];
        for (int j = 0; j < 4; j++) n_raw[8 * j +: 8] = n_line[63 - 8 * n_lane[j] -: 8] & {8{n_keep[j]}};
        n_raw[31:16] = n_raw[31:16] | {16{n_sx && n_raw[15]}};
        opa_r = fv(nfa, n.u.ra); opb_r = fv(nfb, n.u.rb); sfv = fv(nsf, 5'd0);
        sfx = n_latched ? n_ls : sfv; if (n_sx) sfx[31:16] = {16{sfx[15]}};
        n_load = n_sf ? sfx : n_raw;
    end

    // EX ------------------------------------------------------------------------------------
    logic [31:0] alu_r, md_r; logic fn, fv_, fc, fzo, fzu; logic cN, cV, cC, cZo, cZu; logic [31:0] cR; logic cond, md_done, md_go, md_busy;
    logic [3:0] x_hit; logic n_plain; assign n_plain = n.u.a == S_MEM && n.u.op == A_MOVE && n.u.wl;
    always_ff @(posedge clk) if (!xhold) begin
        x <= n; x.v <= n.v && !mhold && !flush && !rst; xl <= nl; x_upd <= n_upd; x_hit <= n_hit;
        x_a <= n.u.a == S_MEM ? n_load : n.u.a == S_REG ? (n_latched ? n_la : opa_r) : n.u.imm;
        x_b <= n.u.b == S_MEM ? n_load : n_latched ? n_lb : opb_r;
        x_plain <= n.u.a == S_MEM && n.u.op == A_MOVE && n.u.wl;
        md_go <= n.u.op inside {A_MULU, A_MULS, A_MULL, A_MULLS, A_DIVL}; md_busy <= 1'b0;
    end else md_busy <= 1'b1;
    wire [1:0] x_sz = x.u.wl ? 2'd2 : x.u.sz;
    wire z = cZu ? cZo : cR == 32'd0;
    always_comb begin
        case (x.u.cc[3:1])
            3'd0: cond = 1'b1; 3'd1: cond = !cC && !z; 3'd2: cond = !cC; 3'd3: cond = !z; 3'd4: cond = !cV; 3'd5: cond = !cN; 3'd6: cond = cN == cV; default: cond = cN == cV && !z;
        endcase
        cond = cond ^ x.u.cc[0];
    end
    trial_alu alu (.op(x.u.op), .sz(x_sz), .a(x_a), .b(x_b), .cond, .x_in(1'b0), .r(alu_r), .n(fn), .v(fv_), .c(fc), .z_other(fzo), .z_use(fzu));
    trial_muldiv md (.clk, .rst(rst), .start(x.v && md_go && !md_busy), .op(x.u.op), .a(x_a), .b(x_b), .done(md_done), .r(md_r));
    assign xhold = x.v && md_go && !md_done;
    wire [31:0] raw = md_go ? md_r : alu_r;
    assign x_res = x.u.call && x.u.br == B_IND ? x.u.imm : x_sz == 2'd2 || x.u.st ? raw : x_sz == 2'd1 ? {x_b[31:16], raw[15:0]} : {x_b[31:8], raw[7:0]};
    logic x_taken, x_mis; logic w_mis, w_taken;
    always_comb begin
        x_taken = x.u.br == B_COND ? cond : x.u.br == B_DBCC ? !cond && x_b[15:0] != 0 : 1'b1;
        case (x.u.br)
            B_NONE:   x_mis = 1'b0;
            B_ALWAYS: x_mis = x.ptaken && x.tbad;
            B_IND:    x_mis = !x.ptaken || x.tgt != x_a[31:1];
            default:  x_mis = x_taken != x.ptaken || (x_taken && x.tbad);
        endcase
    end

    // W -------------------------------------------------------------------------------------
    logic [3:0] w_hit; logic stop;
    assign flush = w.v && w_mis && !xhold;
    assign rp_next = rp_c - 3'(w.v && w.u.call) + 3'(w.v && w.u.ret);
    always_ff @(posedge clk) begin
        if (!xhold) begin
            w <= x; w.v <= x.v && !flush && !stop; w_res <= x_res; w_upd <= x_upd; wl <= xl; w_hit <= x_hit; w_mis <= x_mis; w_taken <= x_taken;
            w_pc <= x.u.br == B_IND ? x_a[31:1] : x_taken ? x.tgt : x.fall;
            if (x.v && !flush && x.u.fl) begin
                cN <= md_go ? md_r[31] : fn; cV <= fv_ && !md_go; cC <= fc && !md_go; cZo <= fzo; cZu <= fzu && !md_go;
                cR <= x_sz == 2'd2 ? raw : x_sz == 2'd1 ? {16'd0, raw[15:0]} : {24'd0, raw[7:0]};
            end
            if (w.v) begin
                if (w.u.upd) gr[{2'b01, w.u.ua}] <= w_upd;
                if (w.u.wr) gr[w.u.rd] <= w_res;
                rp_c <= rp_next;
            end
            y_res <= w_res; yl <= wl; y_sz <= w.u.sz; y_st <= w.v && w.u.st; z_res <= y_res;
        end
        if (w.v && w.u.halt) stop <= 1'b1;
        if (rst) begin w.v <= 1'b0; stop <= 1'b0; rp_c <= '0; y_st <= 1'b0; end
    end
    assign halted = stop;
    // Branches teach the branch cache; a stale entry in the middle of an instruction is removed from ID.
    logic [31:1] w_last;
    always_ff @(posedge clk) if (!xhold) w_last <= x.fall - 31'd1;
    assign learn_busy = w.v && w.u.br != B_NONE && (w_taken || w.pmark);
    assign learn = (learn_busy && !xhold) || killing;
    assign learn_pc = learn_busy ? w_last : kill_pc;
    assign learn_target = w_taken ? w_pc : w.tgt;
    assign learn_kind = !learn_busy ? 2'd0 : w.u.ret ? 2'd3 : w.u.call ? 2'd2 : 2'd1;
    assign learn_ctr = !w.pmark || w.u.br == B_ALWAYS || w.u.br == B_IND ? 2'd2 + 2'(w.u.br != B_COND) : w_taken ? w.pctr + 2'(w.pctr != 2'd3) : w.pctr - 2'(w.pctr != 2'd0);

    // Stores and refills --------------------------------------------------------------------
    typedef enum logic [2:0] {D_IDLE, D_DRAIN, D_READ, D_FILL, D_AGAIN} dstate_t;
    dstate_t ds; logic [2:0] dn; logic asked, wb_req; logic [2:0] got; logic [63:0] fbuf [4]; logic [255:0] vbuf; logic [31:5] wb_line; logic [3:0] fd;
    logic fill_done; logic [1:0] rd_beat, rd_q; logic rd_v; logic vdirty; logic [1:0] fe, fo;
    wire st_now = w.v && w.u.st && !wl.io && !xhold;
    logic [63:0] st_data; logic [7:0] st_be;
    always_comb begin
        st_data = '0;
        for (int i = 0; i < 4; i++) begin
            logic [2:0] b; logic [7:0] v; b = wl.addr[2:0] + 3'(i);
            v = w.u.sz == 2'd2 ? w_res[31 - 8 * i -: 8] : w.u.sz == 2'd1 ? (i == 0 ? w_res[15:8] : w_res[7:0]) : w_res[7:0];
            st_data[63 - 8 * b -: 8] = v;
        end
    end
    wire fill_we = ds == D_FILL && got > dn;
    assign cwe = fill_we ? 4'b0001 << victim : st_now ? w_hit : 4'd0;
    assign cwei = fill_we ? {fill_line[11:5], dn[1:0]} : wl.ei; assign cwoi = fill_we ? {fill_line[11:5], dn[1:0]} : wl.oi;
    assign cbe = fill_we ? 8'hFF : wl.be; assign cwd = fill_we ? fbuf[dn[1:0]] : st_data;
    assign vset = nl.addr[11:5];
    assign dwe = fill_we && dn == 3'd3 ? 4'b0001 << victim : st_now ? w_hit : 4'd0; assign dwd = !fill_we; assign dwa = fill_we ? fill_line[11:5] : wl.addr[11:5];
    assign twe = (ds == D_READ && dn == 3'd0) || (fill_we && dn == 3'd3) ? 4'b0001 << victim : 4'd0;
    assign twd = {ds == D_FILL, fill_line[31:12]};
    assign fsm_rd = ds == D_READ || ds == D_DRAIN; assign fsm_row = {fill_line[11:5], ds == D_DRAIN ? 2'd0 : dn[1:0] + 2'd1};
    assign mhold = n_miss || ds != D_IDLE;
    assign fill_done = fill_we && dn == 3'd3;
    assign d_req = wb_req || (ds != D_IDLE && !asked); assign d_we = wb_req; assign d_addr = wb_req ? wb_line : fill_line; assign d_wdata = vbuf;
    always_ff @(posedge clk) begin
        if (d_valid) begin
            fbuf[got[1:0]] <= d_data; got <= got + 3'd1;
        end
        if (d_req && d_ack) begin if (wb_req) wb_req <= 1'b0; else asked <= 1'b1; end
        case (ds)
            D_IDLE: if (n_miss && !wb_req && !xhold && !flush) begin ds <= D_DRAIN; dn <= '0; asked <= 1'b0; got <= '0; fill_line <= nl.addr[31:5]; victim <= victim + 2'd1; end
            D_DRAIN: begin
                dn <= dn + 3'(!xhold);                               // older stores reach the cache
                if (dn == 3'd4) begin ds <= D_READ; dn <= '0; wb_line <= {tq[victim][19:0], fill_line[11:5]}; vdirty <= dirty_q[victim] && tq[victim][20]; end
            end
            D_READ: begin
                vbuf <= {vbuf[191:0], dq[victim]};
                dn <= dn + 3'd1;
                if (dn == 3'd3) begin ds <= D_FILL; dn <= '0; wb_req <= vdirty; end
            end
            D_FILL: if (fill_we) begin dn <= dn + 3'd1; if (dn == 3'd3) ds <= D_AGAIN; end
            default: ds <= D_IDLE;
        endcase
        if (rst) begin ds <= D_IDLE; wb_req <= 1'b0; victim <= '0; got <= '0; end
    end
    assign io_we = w.v && w.u.st && wl.io && !xhold; assign io_addr = wl.addr; assign io_data = w_res;
    assign retired = w.v && w.last && !xhold;
`ifdef VERILATOR
    logic [31:0] sim_fall; assign sim_fall = {w.fall, 1'b0};
`endif
    always_ff @(posedge clk) events <= {4'd0, mhold, rrstall && !hold_a, flush, mconf};
endmodule
