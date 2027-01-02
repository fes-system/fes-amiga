// SPDX-License-Identifier: GPL-3.0-or-later
// The A500's memories in one chip of the DE25-Nano's SDRAM, an ISSI
// IS42VM16320G-6, on the machine's own 28.4 MHz clock.
//
// A colour clock has eight machine clocks and two fixed slots of one random
// access each. The first belongs to the chip bus, so every chip bus cycle
// finds its word in time and no memory traffic can delay the machine. The
// second goes to the CPU's own memories, ROM and fast RAM; a CPU bus cycle
// takes two colour clocks at least, so every other second slot is free for a
// refresh or for the firmware on its way in.
//
//   phase      1    2    3      4    5     6    7      0    1    2
//   chip bus   req  ACT  RD/WR       data
//   second                           req   ACT  RD/WR       data ack
//
// A write to a pair of words has its second WR in phase 4, for clearing the memory.
//
// The chip's clock is the machine clock inverted, so it samples commands half a
// clock after they leave. At CAS latency 2 a word is on the pins from 8 ns
// after the falling edge one clock after the READ until 2.5 ns after the next
// falling edge, which is where the capture registers take it.
//
// Every access opens its row and closes it with auto-precharge. At 34.9 ns a
// clock that satisfies the chip's tRCD, tRP, tRAS, tRC, tWR and tRFC (18, 18,
// 42, 60, 15 and 80 ns) with the four clocks between slots.
//
// park puts the chip into self refresh, so that it keeps its contents while the
// clock stands still or changes. Nothing starts from the clock in which park comes
// until a refresh after the chip is awake again, and the pins don't move while
// parked is high.
module amiga_sdram (
    input  logic        clk,
    input  logic        rst,              // the chip is set up again after this
    input  logic [2:0]  phase,
    output logic        ready,            // the chip is set up
    input  logic        park,
    output logic        parked,
    output logic        closed,           // requests on the chip bus are not taken

    // Chip bus: one clock in phase 1. Data from the middle of phase 5 to that
    // of the next.
    input  logic        ram_req, ram_we,
    input  logic        ram_pair,         // a write goes to the next word too; ram_addr is even
    input  logic [1:0]  ram_be,
    input  logic [24:0] ram_addr,         // halfwords
    input  logic [15:0] ram_wdata,
    output logic [15:0] ram_rdata,
    // ROM and fast RAM: one clock in phase 5. Data from the middle of phase 1
    // until the next read.
    input  logic        cpu_req, cpu_we,
    input  logic [1:0]  cpu_be,
    input  logic [24:0] cpu_addr,
    input  logic [15:0] cpu_wdata,
    output logic [15:0] cpu_rdata,
    // Firmware: held until ack, which lasts one clock, in phase 2.
    input  logic        io_req,
    input  logic [1:0]  io_be,
    input  logic [24:0] io_addr,
    input  logic [15:0] io_wdata,
    output logic        io_ack,

    output logic        cke, cs_n, ras_n, cas_n, we_n,
    output logic [1:0]  ba, dqm,
    output logic [12:0] a,
    output logic [15:0] dq_o,
    output logic        dq_oe,
    input  logic [15:0] dq_i
);
    typedef enum logic [2:0] {              // {RAS, CAS, WE}, active low
        C_NOP = 3'b111, C_ACT = 3'b011, C_READ = 3'b101, C_WRITE = 3'b100,
        C_PRE = 3'b010, C_REF = 3'b001, C_MODE = 3'b000
    } command_t;
    command_t command = C_NOP;
    assign {ras_n, cas_n, we_n} = command;
    assign cs_n = 1'b0;

    // Power-up: 144 us with no command (the chip wants 100), then one step per
    // colour clock. Refreshes on both sides of the mode registers suit either
    // order in the data sheet.
    localparam logic [9:0] SETUP = 10'd512;
    localparam logic [12:0] MODE = 13'h020;           // CAS latency 2, one word
    localparam logic [12:0] EXTENDED_MODE = 13'h000;  // full drive, refresh every bank
    logic [9:0] step;
    assign ready = step == SETUP + 10'd7;

    // The chip wants a refresh every 7.8 us, 27.6 colour clocks. One comes every
    // 26, or one later when the CPU has the slot.
    localparam logic [4:0] REFRESH = 5'd25;
    logic [4:0] since_refresh;
    wire refresh_due = since_refresh >= REFRESH;

    typedef enum logic [1:0] {AWAKE, ASLEEP, WAKING} power_t;
    power_t power = AWAKE;
    assign closed = park || power != AWAKE;

    typedef enum logic [1:0] {S_IDLE, S_CPU, S_IO} source_t;
    source_t    second;                               // who has the second slot
    logic       open, write;                          // a column command follows
    logic       pair;                                 // and another one after it
    logic [1:0] mask;
    logic [9:0] column;

    task automatic activate(input logic [24:0] addr, input logic we, input logic [1:0] be);
        command <= C_ACT;
        {a, ba, column} <= addr;
        open <= 1'b1; write <= we; mask <= ~be;
    endtask

    always_ff @(posedge clk) begin
        command <= C_NOP;
        dqm <= ready ? 2'b00 : 2'b11;
        dq_oe <= 1'b0;
        io_ack <= 1'b0;
        open <= 1'b0;
        if (rst) begin
            power <= AWAKE; cke <= 1'b1; parked <= 1'b0;
            step <= '0; since_refresh <= '0; second <= S_IDLE;
            write <= 1'b0; pair <= 1'b0; mask <= '1; column <= '0; a <= '0; ba <= '0; dq_o <= '0;
        end else begin
            if (open) begin
                command <= write ? C_WRITE : C_READ;
                a <= {2'b00, !pair, column};          // A10: precharge afterwards
                if (write) begin dqm <= mask; dq_oe <= 1'b1; end
                if (pair) begin open <= 1'b1; pair <= 1'b0; column[0] <= 1'b1; end
            end
            case (phase)
                3'd1: begin
                    io_ack <= second == S_IO;
                    dq_o <= ram_wdata;
                    if (ready && ram_req && !closed) activate(ram_addr, ram_we, ram_be);
                    pair <= ready && ram_req && !closed && ram_we && ram_pair;
                end
                3'd5: begin
                    second <= S_IDLE;
                    dq_o <= cpu_req ? cpu_wdata : io_wdata;
                    if (since_refresh != '1) since_refresh <= since_refresh + 5'd1;
                    parked <= 1'b0;
                    if (!ready && park && step < SETUP) begin
                        step <= '0;                       // the chip's quiet time begins again
                        parked <= step == 0;
                    end else if (!ready) begin
                        step <= step + 10'd1;
                        ba <= 2'b00;
                        case (step)
                            SETUP:         begin command <= C_PRE;  a <= 13'h400; end      // all banks
                            SETUP + 10'd1,
                            SETUP + 10'd2: command <= C_REF;
                            SETUP + 10'd3: begin command <= C_MODE; a <= MODE; end
                            SETUP + 10'd4: begin command <= C_MODE; a <= EXTENDED_MODE; ba <= 2'b10; end
                            SETUP + 10'd5,
                            SETUP + 10'd6: command <= C_REF;
                            default: ;
                        endcase
                        since_refresh <= '0;
                    end else if (power == ASLEEP) begin
                        parked <= park;
                        if (!park) begin cke <= 1'b1; power <= WAKING; end
                    end else if (closed) begin            // the refresh that begins the sleep, or ends it
                        command <= C_REF;
                        since_refresh <= '0;
                        if (power == AWAKE) begin cke <= 1'b0; power <= ASLEEP; end
                        else power <= AWAKE;
                    end else if (cpu_req) begin
                        second <= S_CPU;
                        activate(cpu_addr, cpu_we, cpu_be);
                    end else if (refresh_due) begin
                        command <= C_REF;
                        since_refresh <= '0;
                    end else if (io_req) begin
                        second <= S_IO;
                        activate(io_addr, 1'b1, io_be);
                    end
                end
                default: ;
            endcase
        end
    end

    // Two clocks after a READ is on the pins, in the middle of the phase.
    always_ff @(negedge clk) begin
        if (phase == 3'd5) ram_rdata <= dq_i;
        if (phase == 3'd1 && second == S_CPU && !write) cpu_rdata <= dq_i;
    end
endmodule
