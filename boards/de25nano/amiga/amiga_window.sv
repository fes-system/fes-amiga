// SPDX-License-Identifier: GPL-3.0-or-later
// One master into the host's memory for two users: the picture and sound that
// fes_de25_hps_window_capture writes, already at their final addresses, and the
// disks' single accesses.
//
// A write counts as done when the host's memory answers it. The answers come
// in the order of the writes, so a count of the captures ahead finds the disk's.
//
// The capture stops when the machine is held. The disks don't: a hard disk is
// put in then. So the host may take its grant back only when idle says so too.
module amiga_window (
    input  logic         clk, reset_n,    // reset_n resets the host's side as well
    input  logic         grant_valid,
    input  logic [31:0]  grant_base,      // in steps of 4 KiB
    // The capture's master.
    input  logic [31:0]  cap_address,
    input  logic [7:0]   cap_burstcount,
    input  logic         cap_write,
    input  logic [127:0] cap_writedata,
    input  logic [15:0]  cap_byteenable,
    output logic         cap_waitrequest, cap_writeresponsevalid,
    // The disks (amiga_disk_link).
    input  logic         req, we,
    input  logic [27:4]  addr,
    input  logic [15:0]  be,
    input  logic [127:0] wdata,
    output logic         done,
    output logic [127:0] rdata,
    output logic         idle,
    // Avalon master, byte addresses.
    output logic [31:0]  win_address,
    output logic [7:0]   win_burstcount,
    output logic         win_read, win_write,
    output logic [127:0] win_writedata,
    output logic [15:0]  win_byteenable,
    input  logic         win_waitrequest,
    input  logic [127:0] win_readdata,
    input  logic         win_readdatavalid, win_writeresponsevalid
);
    enum logic [1:0] {NONE, COMMAND, READING, WRITING} disk;
    logic [7:0] left;                     // beats of the capture's burst still to come
    logic [4:0] captures, ahead;          // bursts without an answer; those before the disk's write

    wire mine = disk == COMMAND;
    assign win_address     = mine ? {grant_base[31:12] + 20'(addr[27:12]), addr[11:4], 4'd0} : cap_address;
    assign win_burstcount  = mine ? 8'd1 : cap_burstcount;
    assign win_read        = mine && !we;
    assign win_write       = mine ? we : cap_write;
    assign win_writedata   = mine ? wdata : cap_writedata;
    assign win_byteenable  = mine ? be : cap_byteenable;
    assign cap_waitrequest = mine || win_waitrequest;
    assign idle            = disk == NONE;

    wire cap_beat = cap_write && !cap_waitrequest;
    wire cap_last = cap_beat && (left == 0 ? cap_burstcount == 8'd1 : left == 8'd1);
    // The master is free after this clock: no burst in progress, no command waiting.
    wire cap_free = cap_write ? cap_last : left == 0;
    wire answered = disk == WRITING && ahead == 0 && win_writeresponsevalid;
    assign cap_writeresponsevalid = win_writeresponsevalid && !answered;

    always_ff @(posedge clk or negedge reset_n)
        if (!reset_n) begin
            disk <= NONE; {left, captures, ahead, done} <= '0;
        end else begin
            done <= 1'b0;
            if (cap_beat) left <= (left == 0 ? cap_burstcount : left) - 8'd1;
            captures <= captures + 5'(cap_last) - 5'(cap_writeresponsevalid);
            case (disk)
                NONE: if (req && !done && grant_valid && cap_free) disk <= COMMAND;
                COMMAND: if (!win_waitrequest) begin
                    disk <= we ? WRITING : READING;
                    ahead <= captures - 5'(win_writeresponsevalid);
                end
                READING: if (win_readdatavalid) begin disk <= NONE; done <= 1'b1; end
                WRITING: if (win_writeresponsevalid) begin
                    ahead <= ahead - 5'd1;
                    if (answered) begin disk <= NONE; done <= 1'b1; end
                end
            endcase
        end
    always_ff @(posedge clk) if (win_readdatavalid) rdata <= win_readdata;
    wire unused = &{1'b0, grant_base[11:0]};
endmodule
