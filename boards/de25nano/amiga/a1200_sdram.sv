// SPDX-License-Identifier: GPL-3.0-or-later
// The A1200's memories in one chip of the DE25-Nano's SDRAM, an ISSI
// IS42VM16320G-6. Alice needs 64 bits in the time in which the A500's controller
// (amiga_sdram.sv) reads 16, so the chip runs at three times the machine clock, 85 or
// 86 MHz, at CAS latency 3 and with bursts of four words.
//
// A colour clock has 24 clocks and two fixed slots of one burst each. The first
// belongs to the chip bus, so no other traffic can delay the machine. The second
// goes to the processor's own memories (ROM and fast RAM), to a refresh or to the
// firmware on its way in. step counts the 24 clocks; 0 begins as phase 2 does.
//
//   step       1    3           5 to 9              7 to 10    11
//   chip bus   ACT  RD or WR    four words leave    captured   together
//   step       13   15          17 to 21            19 to 22   23
//   second     ACT  RD or WR    four words leave    captured   together
//
// Commands leave on the rising edge and the chip takes them half a clock later. A word
// leaves the chip two of its clock edges after RD. FES's RAM tester found the start of
// the valid time at the FPGA between 12.5 and 14.1 ns after that edge, at CAS latency 3
// and any rate (docs/de25-sdram.md in fes). At this one it then lasts for some 6 ns, so
// a rising edge, 17.5 ns after the word left, is close to the middle.
//
// Every access opens its row and closes it with auto-precharge. At 11.6 ns a clock
// tRCD, tRP, tRAS, tRC, tWR and tRFC (18, 18, 42, 60, 15 and 80 ns) all fit.
//
// park puts the chips into self refresh, so that they keep their contents while the
// clocks stand still or change. Nothing starts from the clock in which park comes until
// a refresh after the chips are awake again, and the pins don't move while parked is high.
module a1200_sdram #(
    parameter bit CARD = 1'b0             // the second chip is in use
) (
    input  logic        clk, clk3,        // clk3 is three times clk, with a common rising edge
    input  logic        rst,              // on clk; the chip is set up again after this
    input  logic [2:0]  phase,
    output logic        ready,            // the chip is set up
    input  logic        park,
    output logic        parked,
    output logic        closed,           // requests on the chip bus are not taken, and a1230_sdram has to stand still

    // Chip bus: one clock of clk in phase 1. The edges that end phases 5, 6 and 7 can use
    // the data of a read; it has a third of phase 5 to get there.
    input  logic        ram_req, ram_we,
    input  logic [7:0]  ram_be,
    input  logic [24:2] ram_addr,         // eight bytes
    input  logic [63:0] ram_wdata,
    output logic [63:0] ram_rdata,
    // ROM and fast RAM: held until ack, which lasts one clock. Read data stays until the next one's.
    input  logic        cpu_req, cpu_we,
    input  logic [3:0]  cpu_be,
    input  logic [24:1] cpu_addr,         // four bytes
    input  logic [31:0] cpu_wdata,
    output logic [31:0] cpu_rdata,
    output logic        cpu_ack,
    // Firmware: held until ack, which lasts one clock.
    input  logic        io_req,
    input  logic [1:0]  io_be,
    input  logic [24:0] io_addr,          // halfwords
    input  logic [15:0] io_wdata,
    output logic        io_ack,

    // The second chip, for a1230_sdram: where the 24 steps are and what has the slots, and
    // what that module wants on the pins. Without it own_go and holds_second are 0.
    output logic [4:0]  slot_step,
    output logic        slot_first, slot_first_we, slot_second, slot_second_we, slot_command,
    output logic [31:0] in_words,
    input  logic        holds_second, own_go,
    input  logic        own_still,        // that module does, as closed asks for; 1 without it
    input  logic [2:0]  own_command,
    input  logic [1:0]  own_ba, own_dqm,
    input  logic [12:0] own_a,
    input  logic        own_oe,
    input  logic [15:0] own_dq,

    output logic [1:0]  cs_n,
    output logic        cke, ras_n, cas_n, we_n,
    output logic [1:0]  ba, dqm,
    output logic [12:0] a,
    output logic [15:0] dq_o,
    output logic        dq_oe,
    input  logic [15:0] dq_i
);
    // On the machine's clock: requests are registered here, and the slot that ended is reported.
    typedef enum logic [1:0] {S_IDLE, S_CPU, S_IO, S_REFRESH} source_t;
    typedef enum logic [1:0] {AWAKE, ASLEEP, WAKING} power_t;
    typedef struct packed {
        logic        go, we;
        logic [24:0] addr;
        logic [7:0]  be;
        logic [63:0] data;
    } access_t;
    access_t first, second;
    source_t source;
    power_t  power;
    logic    awake;                       // what the chips' clock enable follows
    assign closed = park || power != AWAKE;
    logic    cpu_low;                     // the processor's four bytes are the later ones
    logic    setup;                       // the chip's power-up sequence has the second slot
    logic [9:0] boot;
    logic [4:0] since_refresh;
    // The chip wants a refresh every 7.8 us, 27.6 colour clocks. One comes every 26
    // if the processor leaves room, and takes the slot at 27.
    wire refresh_due  = since_refresh >= 5'd25;
    wire refresh_must = since_refresh >= 5'd26;
    localparam logic [9:0] SETUP = 10'd512;          // 144 us with no command; the chip wants 100
    assign ready = boot == SETUP + 10'd7;
    always_ff @(posedge clk) begin
        cpu_ack <= 1'b0; io_ack <= 1'b0;
        if (rst) begin
            first <= '0; second <= '0; source <= S_IDLE; setup <= 1'b0; boot <= '0; since_refresh <= '0;
            power <= AWAKE; awake <= 1'b1; parked <= 1'b0;
        end else begin
            if (phase == 3'd1)
                first <= '{go: ready && ram_req && !closed, we: ram_we, addr: {ram_addr, 2'b00}, be: ram_be, data: ram_wdata};
            if (phase == 3'd0) begin
                cpu_ack <= source == S_CPU; io_ack <= source == S_IO;
            end
            if (phase == 3'd5) begin
                source <= S_IDLE; setup <= 1'b0;
                second <= '0;
                if (since_refresh != '1) since_refresh <= since_refresh + 5'd1;
                parked <= 1'b0;
                if (!ready && park && boot < SETUP) begin
                    boot <= '0;                            // the chips' quiet time begins again
                    parked <= boot == 0;
                end else if (power == ASLEEP) begin
                    parked <= park;
                    if (!park) begin awake <= 1'b1; power <= WAKING; end
                end else if (ready && closed && (own_still || power == WAKING)) begin
                    // The refresh that begins the sleep, or ends it.
                    source <= S_REFRESH; since_refresh <= '0;
                    if (power == AWAKE) begin awake <= 1'b0; power <= ASLEEP; end
                    else power <= AWAKE;
                end else if (!ready) begin
                    setup <= 1'b1; boot <= boot + 10'd1; since_refresh <= '0;
                end else if (refresh_must || (refresh_due && !cpu_req)) begin
                    source <= S_REFRESH; since_refresh <= '0;
                end else if (cpu_req && !holds_second && !closed) begin
                    source <= S_CPU;
                    second <= '{go: 1'b1, we: cpu_we, addr: {cpu_addr[24:2], 2'b00},
                        be: cpu_addr[1] ? {4'b0000, cpu_be} : {cpu_be, 4'b0000}, data: {2{cpu_wdata}}};
                    cpu_low <= cpu_addr[1];
                end else if (io_req && !holds_second && !closed) begin
                    source <= S_IO;
                    second <= '{go: 1'b1, we: 1'b1, addr: {io_addr[24:2], 2'b00},
                        be: {io_be, 6'b000000} >> {io_addr[1:0], 1'b0}, data: {4{io_wdata}}};
                end
            end
        end
    end

    // On the memory's clock. ----------------------------------------------------------------
    // phase[0] changes with every machine clock, so its edges show where those begin.
    logic [1:0] third;                    // which third of a machine clock
    logic       phase0_q;
    always_ff @(posedge clk3) begin
        phase0_q <= phase[0];
        third <= phase[0] != phase0_q ? 2'd1 : third + 2'd1;
    end
    wire [1:0] now  = phase[0] != phase0_q ? 2'd0 : third;
    wire [2:0] from2 = phase - 3'd2;
    wire [4:0] step = {1'b0, from2, 1'b0} + {2'b0, from2} + {3'b0, now};

    typedef enum logic [2:0] {              // {RAS, CAS, WE}, active low
        C_NOP = 3'b111, C_ACT = 3'b011, C_READ = 3'b101, C_WRITE = 3'b100,
        C_PRE = 3'b010, C_REF = 3'b001, C_MODE = 3'b000
    } command_t;
    localparam logic [12:0] MODE = 13'h032;           // CAS latency 3, four words
    localparam logic [12:0] EXTENDED_MODE = 13'h000;  // full drive, refresh every bank
    command_t command = C_NOP;
    assign {ras_n, cas_n, we_n} = command;
    // Without a second chip in use, its chip select never moves and neither does the first one's.
    logic own = 1'b0, both = 1'b0;       // both: they go to sleep together
    assign cs_n = {!(own || both), own};

    // One access: ACT, the column command two clocks later, and then the beats.
    access_t    cur;
    logic [2:0] beat;                     // counts from ACT; 7: nothing
    always_ff @(posedge clk3) begin
        command <= C_NOP;
        dqm   <= ready ? 2'b00 : 2'b11;
        dq_oe <= 1'b0;
        if (beat != 3'd7) beat <= beat + 3'd1;
        if (step == 5'd0 || step == 5'd12) begin
            cur <= step == 5'd0 ? first : second;
            if (step == 5'd0 ? first.go : second.go) begin
                command <= C_ACT; beat <= 3'd0;
                {a, ba} <= step == 5'd0 ? first.addr[24:10] : second.addr[24:10];
            end else if (step == 5'd12 && setup) begin
                ba <= 2'b00;
                case (boot - 10'd1)
                    SETUP:         begin command <= C_PRE;  a <= 13'h400; end      // all banks
                    SETUP + 10'd1,
                    SETUP + 10'd2: command <= C_REF;
                    SETUP + 10'd3: begin command <= C_MODE; a <= MODE; end
                    SETUP + 10'd4: begin command <= C_MODE; a <= EXTENDED_MODE; ba <= 2'b10; end
                    SETUP + 10'd5,
                    SETUP + 10'd6: command <= C_REF;
                    default: ;
                endcase
            end else if (step == 5'd12 && source == S_REFRESH) command <= C_REF;
        end
        if (beat == 3'd1) begin
            command <= cur.we ? C_WRITE : C_READ;
            {a, ba} <= {3'b001, cur.addr[9:0], cur.addr[11:10]};      // A10: precharge afterwards
        end
        if (cur.we && beat >= 3'd1 && beat <= 3'd4) begin
            dq_oe <= 1'b1; dq_o <= cur.data[63:48]; dqm <= ~cur.be[7:6];
            cur.data <= cur.data << 16; cur.be <= cur.be << 2;
        end
        own <= own_go;
        both <= 1'b0;
        if (step == 5'd12) begin cke <= awake; both <= CARD && cke && !awake; end
        if (own_go) begin command <= command_t'(own_command); {a, ba} <= {own_a, own_ba}; end
        if (own_oe) {dqm, dq_oe, dq_o} <= {own_dqm, 1'b1, own_dq};
        if (rst) begin beat <= 3'd7; cur <= '0; cke <= 1'b1; end
    end
    assign slot_step = step;
    assign {slot_first, slot_first_we, slot_second, slot_second_we} = {first.go, first.we, second.go, second.we};
    assign slot_command = step == 5'd0 || step == 5'd12 || beat == 3'd1;

    // The words of a read, one by one, and then together.
    logic [15:0] pin;
    logic [47:0] words;
    logic        cur_read_second;
    always_ff @(posedge clk3) begin
        pin <= dq_i;
        words <= {words[31:0], pin};
        if (step == 5'd10 && first.go && !first.we) ram_rdata <= {words, pin};
        if (step == 5'd22 && cur_read_second) cpu_rdata <= cpu_low ? {words[15:0], pin} : words[47:16];
        if (step == 5'd13) cur_read_second <= source == S_CPU && !cur.we;
    end
    assign in_words = {words[15:0], pin};
endmodule
