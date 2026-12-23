// SPDX-License-Identifier: GPL-3.0-or-later
// FES 68000: bus unit.
//
// Times every step of the core in half clocks. "phase" counts S0 to S7 of a
// bus cycle, or the four half clocks of an internal step. Even states start
// at clk_en_p (rising CPU clock edge), odd states at clk_en_n. Also makes the
// E clock, the VPA/VMA cycle, bus arbitration and HALT.
module m68000_bus (
    input  logic        clk,
    input  logic        rst,            // power-on reset
    input  logic        cpu_rst,        // processor reset, E keeps running
    input  logic        en_p,
    input  logic        en_n,

    // current step
    input  logic        s_bus,          // needs the bus
    input  logic        s_write,
    input  logic        s_byte,
    input  logic        s_lock,         // keep AS asserted after this read (TAS)
    input  logic [2:0]  s_fc,
    input  logic [31:0] s_addr,         // valid from the start of the step
    input  logic [15:0] s_wdata,
    output logic        step_begin,     // S0 to S1
    output logic        step_end,       // last edge of the step
    output logic        fault_addr,     // with step_end: odd word address
    output logic        fault_bus,      // with step_end: BERR
    output logic        autovec,        // with step_end: VPA ended the cycle
    output logic [15:0] rdata,
    output logic [31:0] cycle_addr,     // full address of the current bus cycle

    // pins
    output logic [23:1] addr,
    output logic        as_n,
    output logic        uds_n,
    output logic        lds_n,
    output logic        rw,
    input  logic [15:0] data_in,
    output logic [15:0] data_out,
    output logic        data_oe,
    output logic [2:0]  fc,
    input  logic        dtack_n,
    input  logic        berr_n,
    input  logic        vpa_n,
    output logic        vma_n,
    output logic        e,
    input  logic        br_n,
    output logic        bg_n,
    input  logic        bgack_n,
    input  logic        halt_n,
    output logic        bus_oe
);
    logic [2:0] phase;
    logic       owner;          // the CPU may start a bus cycle
    logic       locked;         // between the read and write of TAS
    logic       odd;            // word access to an odd address: no strobes
    logic       berr;
    logic       rerun;          // BERR with HALT: repeat the cycle
    logic       vpa;            // VPA was recognised in this cycle
    logic       halt_s;

    // -------------------------------------------------------------- E clock
    // 6 clocks low, 4 high, changes with the falling CPU clock edge.
    logic [3:0] e_cnt;
    always_ff @(posedge clk) begin
        if (rst) begin
            e_cnt <= 4'd0;
            e     <= 1'b0;
        end else if (en_n) begin
            e_cnt <= (e_cnt == 4'd9) ? 4'd0 : e_cnt + 4'd1;
            e     <= (e_cnt >= 4'd5) && (e_cnt != 4'd9);
        end
    end

    // --------------------------------------------------------- step sequence
    wire go       = !s_bus || ((owner || locked) && !halt_s && !rerun);
    wire last     = s_bus ? (phase == 3'd7) : (phase == 3'd3);
    // S4 ends when the cycle is acknowledged; a VPA cycle waits for E
    wire sync_end = vpa && !vma_n && (e_cnt == 4'd8);
    wire ack      = odd || !berr_n || !dtack_n || sync_end;

    assign step_begin = en_n && (phase == 3'd0) && go && !cpu_rst;
    assign step_end   = en_p && last && !rerun;
    assign fault_addr = s_bus && odd;
    assign fault_bus  = s_bus && berr;
    assign autovec    = vpa;

    always_ff @(posedge clk) begin
        if (cpu_rst) begin
            phase    <= 3'd0;
            as_n     <= 1'b1;
            uds_n    <= 1'b1;
            lds_n    <= 1'b1;
            rw       <= 1'b1;
            data_oe  <= 1'b0;
            vma_n    <= 1'b1;
            locked   <= 1'b0;
            odd      <= 1'b0;
            berr     <= 1'b0;
            rerun    <= 1'b0;
            vpa      <= 1'b0;
            fc       <= 3'b110;
        end else begin
            if (phase == 3'd0 && s_bus && go) fc <= s_fc;
            if (en_n) begin
                case (phase)
                3'd0: if (go) begin                         // S0 -> S1
                    phase <= 3'd1;
                    odd   <= s_bus && !s_byte && s_addr[0];
                    berr  <= 1'b0;
                    vpa   <= 1'b0;
                    if (s_bus) begin
                        addr       <= s_addr[23:1];
                        cycle_addr <= s_addr;
                    end
                end
                3'd2: begin                                 // S2 -> S3
                    phase <= 3'd3;
                    if (s_bus && s_write) begin
                        data_out <= s_wdata;
                        data_oe  <= !odd;
                    end
                end
                3'd4: begin                                 // S4 -> S5, or wait
                    if (!vpa_n && !odd) vpa <= 1'b1;
                    if (vpa && e_cnt == 4'd3) vma_n <= 1'b0;
                    if (ack) begin
                        phase <= 3'd5;
                        if (!berr_n && !odd) begin
                            berr  <= halt_n;
                            rerun <= !halt_n;
                        end
                    end
                end
                3'd6: begin                                 // S6 -> S7
                    phase <= 3'd7;
                    rdata <= data_in;
                    uds_n <= 1'b1;
                    lds_n <= 1'b1;
                    if (!s_lock || berr || rerun) begin
                        as_n   <= 1'b1;
                        locked <= 1'b0;
                    end else
                        locked <= 1'b1;
                end
                default: ;
                endcase
            end
            if (en_p) begin
                case (phase)
                3'd1: begin                                 // S1 -> S2
                    phase <= 3'd2;
                    if (s_bus && !odd) begin
                        as_n <= 1'b0;
                        if (s_write) rw <= 1'b0;
                        else begin
                            uds_n <= s_byte && cycle_addr[0];
                            lds_n <= s_byte && !cycle_addr[0];
                        end
                    end
                end
                3'd3: begin                                 // S3 -> S4
                    phase <= s_bus ? 3'd4 : 3'd0;
                    if (s_bus && s_write && !odd) begin
                        uds_n <= s_byte && cycle_addr[0];
                        lds_n <= s_byte && !cycle_addr[0];
                    end
                end
                3'd5: phase <= 3'd6;                        // S5 -> S6
                3'd7: begin                                 // S7 -> next S0
                    phase   <= 3'd0;
                    rw      <= 1'b1;
                    data_oe <= 1'b0;
                    vma_n   <= 1'b1;
                end
                default: ;
                endcase
            end
            // a rerun starts once BERR and HALT are both gone
            if (rerun && phase == 3'd0 && berr_n && halt_n) rerun <= 1'b0;
        end
    end

    // ---------------------------------------------------------- arbitration
    // BR and BGACK are sampled at the falling edge and act at the next rising
    // edge. Once granted, the CPU finishes the cycle in progress and stays off.
    typedef enum logic [1:0] { ARB_CPU, ARB_GRANT, ARB_TAKEN, ARB_REGRANT } arb_t;
    arb_t arb;
    logic br_s, bgack_s;
    // BG waits for AS if a cycle has just started
    wire  starting = s_bus && !locked && (phase == 3'd1);

    always_ff @(posedge clk) begin
        if (rst) begin
            br_s    <= 1'b0;
            bgack_s <= 1'b0;
            halt_s  <= 1'b0;
            arb     <= ARB_CPU;
        end else begin
            if (en_n) begin
                br_s    <= !br_n;
                bgack_s <= !bgack_n;
                halt_s  <= !halt_n;
            end
            if (en_p) case (arb)
            ARB_CPU:
                if (bgack_s)                arb <= ARB_TAKEN;
                else if (br_s && !starting) arb <= ARB_GRANT;
            ARB_GRANT:
                if (bgack_s)                arb <= ARB_TAKEN;
                else if (!br_s)             arb <= ARB_CPU;
            ARB_TAKEN:
                if (!bgack_s)               arb <= br_s ? ARB_GRANT : ARB_CPU;
                else if (br_s)              arb <= ARB_REGRANT;
            ARB_REGRANT:
                if (!bgack_s)               arb <= br_s ? ARB_GRANT : ARB_CPU;
                else if (!br_s)             arb <= ARB_TAKEN;
            endcase
        end
    end

    assign bg_n  = !(arb == ARB_GRANT || arb == ARB_REGRANT);
    assign owner = (arb == ARB_CPU);

    wire in_cycle = (s_bus && phase != 3'd0) || locked;
    assign bus_oe = !cpu_rst && (in_cycle || (owner && !halt_s));
endmodule
