// SPDX-License-Identifier: GPL-3.0-or-later
// The 64 MiB of fast RAM of the A4000's fast processor card (fast_card.sv): all of the DE25-Nano's second SDRAM chip.
// The two chips share every pin but chip select, and a1200_sdram.sv has the first one and the pins. This module gives
// its chip commands for the clocks that are left over, so the machine's own accesses stay where they are.
//
// Everything is a line of 32 bytes. A read is four bursts of four words from one open row, the eight bytes that the
// processor waits for first. A write is sixteen single words, so that it can stop for the other chip at any of them.
//
// slot_step counts the 24 clocks of a colour clock as in a1200_sdram.sv. A command that this module gives in step s is on
// the pins with its data (written) in the clock after it, and the words of a read are there from s + 3 to s + 6, counted the
// same way. The first chip has its commands in steps 0 and 2 and its words in 2 to 5 (written) or 5 to 8 (read),
// and those of the second slot 12 later. Between two chips that drive the data lines there is a clock
// of rest. The masks of a write also reach words that the other chip sends two clocks later; a line is written
// whole, so only the first chip's masks matter. What starts before a step that is not decided yet has to
// end before it, whatever it brings. holds_second keeps the second slot free while this module reads.
//
// Before the processor starts, the whole chip is cleared, line by line. That takes a little more than half a second.
module fast_card_sdram #(
    parameter bit CLEAR = 1'b1            // 0 saves a simulation the time
) (
    input  logic         clk3, rst,       // rst: as a1200_sdram's
    input  logic         start,           // the chips had their quiet time after power-up
    output logic         cleared,         // the card may start
    // The card, whose clock is twice clk3.
    input  logic         mem_read, mem_write,
    input  logic [25:5]  mem_addr,
    input  logic [1:0]   mem_first,
    input  logic [255:0] mem_wdata,
    output logic [3:0]   mem_got,
    (* ramstyle = "logic" *) output logic [63:0] mem_rdata [4],          // a RAM with two clocks promises less than registers
    output logic         mem_wrote,
    // a1200_sdram.
    input  logic         still,           // a1200_sdram's closed: start nothing
    output logic         stands,
    input  logic [4:0]   slot_step,
    input  logic         slot_first, slot_first_we, slot_second, slot_second_we,
    input  logic         slot_command,    // it uses the command pins in this clock
    output logic         holds_second,
    output logic         own_go,          // this module does, and select says which chip it is for
    output logic [2:0]   own_command,
    output logic [1:0]   own_ba, own_dqm,
    output logic [12:0]  own_a,
    output logic         own_oe,
    output logic [15:0]  own_dq,
    input  logic [31:0]  in_words         // the last two words from the pins
);
    localparam logic [2:0] C_ACT = 3'b011, C_READ = 3'b101, C_WRITE = 3'b100, C_PRE = 3'b010, C_REF = 3'b001, C_MODE = 3'b000;
    localparam logic [12:0] MODE = 13'h232;           // CAS latency 3, reads of four words, writes of one
    localparam logic [12:0] EXTENDED_MODE = 13'h000;  // full drive, refresh every bank
    // Every 7.8 us, 663 clocks at 85 MHz. A line in the way takes 60 at most.
    localparam logic [9:0]  REFRESH = 10'd590;

    typedef enum logic [2:0] {S_SETUP, S_IDLE, S_ACT, S_READ, S_WRITE, S_REST} state_t;
    state_t       state = S_SETUP;
    logic         writing, read_seen, write_seen;
    logic [3:0]   rest;                   // clocks until the next command
    logic [2:0]   setup;
    logic [9:0]   since_refresh;
    logic [3:0]   n;                      // words written, or bursts read
    logic [25:5]  line;
    logic [255:0] data;
    logic [20:0]  clearing;
    logic         refresh_due;
    assign stands = still && state == S_IDLE;
    assign holds_second = state != S_IDLE && !writing;

    // Where the four words of a read, or one that is written, can go.
    logic read_fits, write_fits;
    always_comb begin
        read_fits = slot_step <= 5'd18 && !(slot_first && slot_step < (slot_first_we ? 5'd5 : 5'd7));
        if (slot_step >= 5'd12 && slot_second) read_fits = slot_second_we && slot_step inside {5'd17, 5'd18};
        write_fits = !(slot_first && slot_step < (slot_first_we ? 5'd7 : 5'd10)) &&
                     !(slot_step >= 5'd12 && slot_second && slot_step < (slot_second_we ? 5'd19 : 5'd22));
    end

    wire [1:0] eight = mem_first + n[1:0];
    always_comb begin
        own_go = 1'b0; own_command = C_ACT; own_ba = line[12:11]; own_a = line[25:13];
        own_oe = 1'b0; own_dq = data[255:240]; own_dqm = 2'b00;
        case (state)
            S_SETUP: if (start && rest == 0 && !slot_command && setup != 3'd5) begin
                own_go = 1'b1; own_ba = 2'b00;
                case (setup)
                    3'd0:       begin own_command = C_PRE; own_a = 13'h400; end      // all banks
                    3'd1, 3'd2: own_command = C_REF;
                    3'd3:       begin own_command = C_MODE; own_a = MODE; end
                    default:    begin own_command = C_MODE; own_a = EXTENDED_MODE; own_ba = 2'b10; end
                endcase
            end
            S_IDLE: if (refresh_due && !slot_command && !still) begin own_go = 1'b1; own_command = C_REF; end
            S_ACT:  own_go = !slot_command;
            S_READ: if (rest == 0 && !slot_command && read_fits) begin                // A10: precharge afterwards
                own_go = 1'b1; own_command = C_READ; own_a = {2'b00, n[1:0] == 2'd3, line[10:5], eight, 2'b00};
            end
            S_WRITE: if (rest == 0 && !slot_command && write_fits) begin
                own_go = 1'b1; own_command = C_WRITE; own_a = {2'b00, n == 4'd15, line[10:5], n}; own_oe = 1'b1;
            end
            default: ;
        endcase
    end

    logic [7:0]  lands;                   // [n]: a read's command was n + 1 clocks ago
    logic [31:0] half;
    logic [1:0]  landed;
    always_ff @(posedge clk3)
        if (rst) begin
            state <= S_SETUP; setup <= '0; rest <= '0; since_refresh <= '0; refresh_due <= 1'b0; writing <= 1'b0; lands <= '0; landed <= '0;
            cleared <= !CLEAR; clearing <= '0; mem_got <= '0; mem_wrote <= 1'b0; read_seen <= 1'b0; write_seen <= 1'b0; n <= '0;
        end else begin
            if (rest != 0) rest <= rest - 4'd1;
            if (since_refresh != '1) since_refresh <= since_refresh + 10'd1;
            refresh_due <= since_refresh >= REFRESH;
            case (state)
                S_SETUP: begin
                    since_refresh <= '0;
                    if (own_go) begin setup <= setup + 3'd1; rest <= 4'd8; end
                    if (setup == 3'd5 && rest == 0) state <= S_IDLE;
                end
                S_IDLE: if (!still) begin
                    n <= '0;
                    if (refresh_due) begin
                        if (own_go) begin since_refresh <= '0; refresh_due <= 1'b0; state <= S_REST; rest <= 4'd6; end      // tRFC
                    end else if (!cleared) begin line <= clearing; data <= '0; writing <= 1'b1; state <= S_ACT; end
                    else if (mem_write != write_seen) begin
                        write_seen <= mem_write; line <= mem_addr; data <= mem_wdata; writing <= 1'b1; state <= S_ACT;
                    end else if (mem_read != read_seen) begin
                        read_seen <= mem_read; line <= mem_addr; writing <= 1'b0; state <= S_ACT;
                    end
                end
                S_ACT: if (own_go) begin state <= writing ? S_WRITE : S_READ; rest <= 4'd1; end       // tRCD
                S_READ: if (own_go) begin
                    n <= n + 4'd1; rest <= 4'd3;
                    if (n[1:0] == 2'd3) begin state <= S_REST; rest <= 4'd6; end                       // the last words, and tRP
                end
                S_WRITE: if (own_go) begin
                    n <= n + 4'd1; data <= data << 16;
                    if (n == 4'd15) begin
                        state <= S_REST; rest <= 4'd3;                                                 // tWR and tRP
                        if (cleared) mem_wrote <= write_seen; else clearing <= clearing + 21'd1;
                        if (&clearing) cleared <= 1'b1;
                    end
                end
                default: if (rest == 0) begin state <= S_IDLE; writing <= 1'b0; end
            endcase
            // The four words of a burst, two by two.
            lands <= {lands[6:0], own_go && own_command == C_READ && state == S_READ};
            if (lands[5]) half <= in_words;
            if (lands[7]) begin mem_rdata[landed] <= {half, in_words}; mem_got[landed] <= !mem_got[landed]; landed <= landed + 2'd1; end
        end
endmodule
