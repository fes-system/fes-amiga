// SPDX-License-Identifier: GPL-3.0-or-later
`include "fes_de25_save_memory.vh"
// Keeps the CD32's save memory (eeprom_24c08) with the host: fes.fabric.de25-save-memory.
// While the machine is held, the host puts a game's 1 KiB into the window and this
// loads it. When the machine has written, the whole KiB goes out again, into one of
// two places by turns, and then the number that says which one is good.
//
// The machine can write again during a copy. Then the copy begins anew after that, and
// nothing points to the broken one. A transfer that a hold cuts off is not copied.
module amiga_save_memory (
    input  logic         clk, rst,
    input  logic         held,            // the machine's reset
    output logic         busy,            // something the machine wrote is still to go out
    // eeprom_24c08.
    output logic         nv_we,
    output logic [9:0]   nv_addr,
    output logic [7:0]   nv_wdata,
    input  logic [7:0]   nv_rdata,
    input  logic         nv_idle, nv_changed,
    // The window (amiga_window_share): held until done, which lasts one clock.
    output logic         req, we,
    output logic [27:4]  addr,
    output logic [127:0] wdata,
    input  logic         done,
    input  logic [127:0] rdata
);
    localparam logic [27:4] BASE    = 24'(`FES_DE25_SAVE_MEMORY_WINDOW_OFFSET >> 4),
                            OFFER   = BASE + 24'(`FES_DE25_SAVE_MEMORY_OFFER_OFFSET >> 4),
                            RESTORE = BASE + 24'(`FES_DE25_SAVE_MEMORY_RESTORE_OFFSET >> 4),
                            READY   = BASE + 24'(`FES_DE25_SAVE_MEMORY_READY_OFFSET >> 4),
                            HEAD    = BASE + 24'(`FES_DE25_SAVE_MEMORY_HEAD_OFFSET >> 4),
                            SAVED   = BASE + 24'(`FES_DE25_SAVE_MEMORY_RESTORE_IMAGE_OFFSET >> 4),
                            EVEN    = BASE + 24'(`FES_DE25_SAVE_MEMORY_EVEN_IMAGE_OFFSET >> 4),
                            ODD     = BASE + 24'(`FES_DE25_SAVE_MEMORY_ODD_IMAGE_OFFSET >> 4);

    enum logic [3:0] {TELL_SIZE, PAUSE, ASK, FETCH, LOAD, ANSWER, REST, READ, STORE, PUBLISH} state;
    logic [11:0]  wait_count;
    logic         image;                  // the host has one
    logic         partial;                // a transfer that has written goes on
    logic         dirty;                  // such a transfer has ended since the last copy began
    logic         broken;                 // written since the last copy began, which can't be whole then
    logic         second;                 // of the two clocks that a byte takes to read
    logic [31:0]  number, value;          // of the copy that was published last
    logic [127:0] beat;
    wire  [31:0]  next = number + 32'd1;

    assign busy     = partial || dirty || state inside {READ, STORE, PUBLISH};
    assign req      = state inside {TELL_SIZE, ASK, FETCH, ANSWER, STORE, PUBLISH};
    assign we       = !(state inside {ASK, FETCH});
    assign nv_we    = state == LOAD;
    assign nv_wdata = beat[7:0];
    assign wdata    = state == STORE ? beat : {64'd0, value, `FES_DE25_SAVE_MEMORY_MAGIC};
    always_comb begin
        addr = OFFER; value = 32'd1024;
        case (state)
            ASK:     addr = RESTORE;
            FETCH:   addr = SAVED + 24'(nv_addr[9:4]);
            ANSWER:  begin addr = READY; value = image ? `FES_DE25_SAVE_MEMORY_RESTORE_IMAGE : `FES_DE25_SAVE_MEMORY_RESTORE_BLANK; end
            STORE:   addr = (next[0] ? ODD : EVEN) + 24'(nv_addr[9:4]);
            PUBLISH: begin addr = HEAD; value = next; end
            default: ;
        endcase
    end

    always_ff @(posedge clk)
        if (rst) begin
            state <= TELL_SIZE; {wait_count, image, partial, dirty, broken, second, number, beat, nv_addr} <= '0;
        end else begin
            case (state)
                TELL_SIZE: if (done) state <= PAUSE;
                PAUSE: begin wait_count <= wait_count + 12'd1; if (&wait_count) state <= ASK; end
                ASK: if (done) begin
                    state <= PAUSE; image <= rdata[32 +: 32] == `FES_DE25_SAVE_MEMORY_RESTORE_IMAGE;
                    if (rdata[31:0] == `FES_DE25_SAVE_MEMORY_MAGIC) begin
                        if (rdata[32 +: 32] == `FES_DE25_SAVE_MEMORY_RESTORE_IMAGE) state <= FETCH;
                        if (rdata[32 +: 32] == `FES_DE25_SAVE_MEMORY_RESTORE_BLANK) state <= ANSWER;
                    end
                end
                FETCH: if (done) begin beat <= rdata; state <= LOAD; end
                LOAD: begin
                    beat <= beat >> 8; nv_addr <= nv_addr + 10'd1;
                    if (&nv_addr[3:0]) state <= &nv_addr ? ANSWER : FETCH;
                end
                ANSWER: if (done) state <= REST;
                REST: if (dirty && !partial && nv_idle) begin state <= READ; nv_addr <= '0; second <= 1'b0; {dirty, broken} <= '0; end
                // The memory reads for this port only while it is idle.
                READ: if (broken) state <= REST;
                    else if (!second) second <= nv_idle;
                    else begin
                        second <= 1'b0; beat <= {nv_rdata, beat[127:8]};
                        if (&nv_addr[3:0]) state <= STORE; else nv_addr <= nv_addr + 10'd1;
                    end
                STORE: if (done) begin
                    nv_addr <= nv_addr + 10'd1; state <= &nv_addr ? PUBLISH : broken ? REST : READ;
                end
                PUBLISH: if (done) begin number <= next; state <= REST; end
                default: state <= TELL_SIZE;
            endcase
            if (nv_changed) broken <= 1'b1;
            // A hold that cuts such a transfer off leaves nothing whole to copy.
            if (held && (nv_changed || partial && !nv_idle)) {partial, dirty} <= '0;
            else if (nv_changed) partial <= 1'b1;
            else if (partial && nv_idle) begin partial <= 1'b0; dirty <= 1'b1; end
        end
endmodule

// The window's single accesses for two users, who take turns.
module amiga_window_share (
    input  logic         clk, rst,
    input  logic [1:0]   user_req, user_we,
    input  logic [1:0][27:4]  user_addr,
    input  logic [1:0][15:0]  user_be,
    input  logic [1:0][127:0] user_wdata,
    output logic [1:0]   user_done,
    // amiga_window.
    output logic         req, we,
    output logic [27:4]  addr,
    output logic [15:0]  be,
    output logic [127:0] wdata,
    input  logic         done
);
    logic user;
    assign req       = user_req[user];
    assign we        = user_we[user];
    assign addr      = user_addr[user];
    assign be        = user_be[user];
    assign wdata     = user_wdata[user];
    assign user_done = {done && user, done && !user};
    always_ff @(posedge clk)
        if (rst) user <= 1'b0;
        else if ((done || !req) && user_req[!user]) user <= !user;
endmodule
