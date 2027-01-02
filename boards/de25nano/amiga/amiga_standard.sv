// SPDX-License-Identifier: GPL-3.0-or-later
// PAL or NTSC: retunes the machine's PLL to the standard that the host has chosen.
//
// The PLL starts at the NTSC machine's clocks, the faster ones, which the fit is for. The host's choice
// comes while the machine is held (fes_machine_model), and a first retune follows every reset. ntsc is then
// what the machine is, and settled says that its clock is that standard's.
//
//   machine_clk   settled falls, which parks the machine and its SDRAM. Once quiet has said long
//                 enough that nothing on this clock is under way, go rises.
//   clk_sys       holds the host's words back, retunes, waits for the lock, and answers with done.
//   machine_clk   go falls, and with it done; settled rises.
//
// New N and M recalibrate the PLL, and its outputs stop or go wrong for a while. Nothing on them may depend on
// a clock edge then: each register on machine_clk sees inputs that don't change, a counter at most. If the
// PLL finds no lock, done never comes: the machine stays held and the host's request stays unanswered.
module amiga_standard #(
    // {C3, C2, C1, C0, M, N} as whole dividers; a C that the PLL doesn't have is 0.
    parameter logic [53:0] PAL = '0, NTSC = '0,
    parameter int LOCK_TIMEOUT = 1_000_000,        // 10 ms
    parameter int READY_RETRY = 50_000,
    parameter int REST = 1000,                     // clocks of clk_sys from the lock to the machine: 10 us
    parameter int QUIET = 8192                     // clocks of machine_clk that quiet has to last
) (
    input  logic        clk_sys, reset_n, machine_clk, machine_reset_n,
    input  logic        ntsc,                      // on machine_clk; stays while settled is low
    input  logic        quiet,
    output logic        settled,
    // The host's word on its way to the machine's clock.
    input  logic [31:0] host_gpo,
    output logic [31:0] gpo = 32'd0,               // as fes_de25_computer_transport starts
    // The PLL's reconfiguration bus, on clk_sys.
    input  logic        pll_locked,
    output logic [8:0]  pll_address,
    output logic        pll_read, pll_write,
    output logic [7:0]  pll_writedata,
    input  logic [7:0]  pll_readdata
);
    // On the machine's clock. ------------------------------------------------------
    (* preserve, dont_merge *) logic go = 1'b0;
    (* preserve, dont_merge *) logic ntsc_source = 1'b0;         // still since long before go
    (* preserve, dont_merge *) logic done = 1'b0;
    (* async_reg = "true", altera_attribute = "-name SYNCHRONIZER_IDENTIFICATION FORCED_IF_ASYNCHRONOUS" *)
    logic [1:0] done_sync = 2'b00;
    logic [$clog2(QUIET + 1)-1:0] calm;
    logic       tuned = 1'b0, tuned_ntsc = 1'b0;   // the PLL is known to be at a standard's clocks, and at which
    assign settled = tuned && tuned_ntsc == ntsc && !go && !done_sync[1];
    always_ff @(posedge machine_clk or negedge machine_reset_n)
        if (!machine_reset_n) {done_sync, go, tuned, tuned_ntsc, calm} <= '0;
        else begin
            done_sync <= {done_sync[0], done};
            if (settled || !quiet || go) calm <= '0; else if (calm != $bits(calm)'(QUIET)) calm <= calm + 1'b1;
            if (go && done_sync[1]) begin
                go <= 1'b0; tuned <= 1'b1; tuned_ntsc <= ntsc_source;
            end else if (!settled && quiet && calm == $bits(calm)'(QUIET) && !done_sync[1]) go <= 1'b1;
        end
    always_ff @(posedge machine_clk) if (!go) ntsc_source <= ntsc;

    // On the host's clock. ---------------------------------------------------------
    (* async_reg = "true", altera_attribute = "-name SYNCHRONIZER_IDENTIFICATION FORCED_IF_ASYNCHRONOUS" *)
    logic [1:0] go_sync = 2'b00;
    (* async_reg = "true", altera_attribute = "-name SYNCHRONIZER_IDENTIFICATION FORCED_IF_ASYNCHRONOUS" *)
    logic [1:0] lock_sync = 2'b00;
    (* async_reg = "true", altera_attribute = "-name SYNCHRONIZER_IDENTIFICATION FORCED_IF_ASYNCHRONOUS" *)
    logic [1:0] ntsc_sync = 2'b00;
    always_ff @(posedge clk_sys) begin
        go_sync <= {go_sync[0], go}; lock_sync <= {lock_sync[0], pll_locked}; ntsc_sync <= {ntsc_sync[0], ntsc_source};
    end

    // The bridge and this sequence don't start again with the host's reset, which could come in the middle
    // of a retune. go falls with that reset, and then the sequence ends without an answer.
    logic [3:0] awake = '0;
    always_ff @(posedge clk_sys) awake <= {awake[2:0], 1'b1};

    typedef enum logic [2:0] {IDLE, SELECT, START, SETTLE, ANSWER} state_t;
    state_t      state = IDLE;
    logic        wanted = 1'b0, lapsed = 1'b0, open = 1'b0;
    logic [$clog2(REST + 1)-1:0] rest = '0;
    logic        waits, unlocked, unknown;
    always_ff @(posedge clk_sys) begin
        if (!go_sync[1]) lapsed <= 1'b1;
        case (state)
            IDLE: if (go_sync[1] && awake[3]) begin
                wanted <= ntsc_sync[1]; lapsed <= 1'b0; state <= SELECT;
            end
            SELECT: state <= START;
            START: begin
                rest <= '0;
                if (!waits) state <= SETTLE;
            end
            SETTLE:
                if (!lock_sync[1] || unlocked || unknown) begin
                    rest <= '0;
                    if (lapsed) state <= IDLE;
                end else if (rest == $bits(rest)'(REST)) state <= lapsed ? IDLE : ANSWER;
                else rest <= rest + 1'b1;
            default: if (!go_sync[1]) state <= IDLE;
        endcase
        done <= state == ANSWER;
        // The host's words pass while the machine's clock is sure to run.
        if (!reset_n) open <= 1'b0;
        else if (state == IDLE) open <= open && !go_sync[1];
        else if (state == ANSWER) open <= !go_sync[1];
        else open <= 1'b0;
        if (open && !go_sync[1]) gpo <= host_gpo;
    end

    // {odd, bypass, high[7:0], low[7:0]}, as the bridge takes a divider.
    function automatic logic [17:0] counter(input logic [8:0] n);
        counter = n <= 9'd1 ? 18'h1_0101 : {n[0], 1'b0, 8'((n + 9'd1) >> 1), 8'(n >> 1)};
    endfunction
    function automatic logic [125:0] outputs(input logic [53:0] set);
        outputs = '0;
        for (int i = 0; i < 4; i++) outputs[18*i +: 18] = counter(set[18 + 9*i +: 9]);
    endfunction
    function automatic logic [6:0] used(input logic [53:0] set);
        used = '0;
        for (int i = 0; i < 4; i++) used[i] = set[18 + 9*i +: 9] != 0;
    endfunction
    // The bridge picks a whole set of dividers by the word for K, here 0 for PAL and 1 for NTSC.
    fes_pll_reconfig_hvio #(
        .NUM_OUTPUTS(4), .LOCK_TIMEOUT_CYCLES(LOCK_TIMEOUT), .READY_RETRY_CYCLES(READY_RETRY), .NUM_PROFILES(2),
        .PROFILE_K({32'd1, 32'd0}), .PROFILE_N({counter(NTSC[8:0]), counter(PAL[8:0])}),
        .PROFILE_M({counter(NTSC[17:9]), counter(PAL[17:9])}), .PROFILE_C_MASK({used(NTSC), used(PAL)}),
        .PROFILE_C({outputs(NTSC), outputs(PAL)}), .PROFILE_CDIV_DEN({2{16'd1}})
    ) bridge (
        .mgmt_clk(clk_sys), .mgmt_reset(!awake[3]), .mgmt_waitrequest(waits), .mgmt_read(1'b0),
        .mgmt_write(state == SELECT || state == START), .mgmt_readdata(),
        .mgmt_address(state == SELECT ? 6'h07 : 6'h02), .mgmt_writedata({31'd0, wanted}),
        .pll_locked, .core_avl_address(pll_address), .core_avl_read(pll_read), .core_avl_write(pll_write),
        .core_avl_writedata(pll_writedata), .core_avl_readdata(pll_readdata),
        .init_done(), .reconfig_busy(), .active_profile(), .cdiv_enable(), .cdiv_pulse_num(), .cdiv_pulse_den(),
        .reconfig_count(), .unmapped_k(unknown), .lock_timeout(unlocked));
endmodule
