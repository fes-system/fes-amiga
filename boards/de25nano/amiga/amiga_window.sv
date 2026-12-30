// SPDX-License-Identifier: GPL-3.0-or-later
// One master into the host's memory for three users: the picture and sound that
// fes_de25_hps_window_capture writes, already at their final addresses, the
// disks' single accesses, and the graphics board's bursts, in the window's upper half.
//
// A write counts as done when the host's memory answers it. The answers come
// in the order of the writes, and a queue knows whose they are. Reads are only
// under way for one user at a time. The graphics board gives way after each burst.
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
    // The graphics board (gfx_board).
    input  logic [26:4]  gfx_address,
    input  logic [6:0]   gfx_burstcount,
    input  logic         gfx_read, gfx_write,
    input  logic [127:0] gfx_writedata,
    input  logic [15:0]  gfx_byteenable,
    output logic         gfx_waitrequest, gfx_readdatavalid, gfx_writeresponsevalid,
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
    typedef enum logic [1:0] {CAPTURE, DISK, GFX} user_t;
    user_t      user, whose [16];         // who has the master; the writes without an answer
    logic [3:0] first, next;
    logic [4:0] writes;
    logic [7:0] left;                     // beats of a write burst still to come
    logic [8:0] reads;                    // beats that the graphics board waits for

    // As many writes as the master may have under way. Only a new burst waits for that.
    wire         full = writes == 5'd16 && left == 0;
    wire         read = user == GFX ? gfx_read : user == DISK && !we;
    wire         write = user == GFX ? gfx_write : user == DISK ? we : cap_write;
    logic [27:4] place;
    assign place           = user == GFX ? {1'b1, gfx_address} : addr;
    assign win_address     = user == CAPTURE ? cap_address : {grant_base[31:12] + 20'(place[27:12]), place[11:4], 4'd0};
    assign win_burstcount  = user == GFX ? {1'b0, gfx_burstcount} : user == DISK ? 8'd1 : cap_burstcount;
    assign win_read        = read;
    assign win_write       = write && !full;
    assign win_writedata   = user == GFX ? gfx_writedata : user == DISK ? wdata : cap_writedata;
    assign win_byteenable  = user == GFX ? gfx_byteenable : user == DISK ? be : cap_byteenable;
    wire   stop            = win_waitrequest || (write && full);
    assign cap_waitrequest = user != CAPTURE || stop;
    assign gfx_waitrequest = user != GFX || stop;
    assign idle            = disk == NONE;

    wire beat = win_write && !win_waitrequest;
    wire last = beat && (left == 0 ? win_burstcount == 8'd1 : left == 8'd1);
    // The master is free after this clock: no burst in progress, no command waiting.
    wire free = read ? !win_waitrequest : write ? last : left == 0;
    wire gfx_wants = (gfx_read || gfx_write) && grant_valid;
    assign cap_writeresponsevalid = win_writeresponsevalid && whose[first] == CAPTURE;
    assign gfx_writeresponsevalid = win_writeresponsevalid && whose[first] == GFX;
    assign gfx_readdatavalid      = win_readdatavalid && disk != READING;
    wire   disk_written           = win_writeresponsevalid && whose[first] == DISK;

    always_ff @(posedge clk or negedge reset_n)
        if (!reset_n) begin
            disk <= NONE; user <= CAPTURE; {left, first, next, writes, reads, done} <= '0;
        end else begin
            done <= 1'b0;
            if (beat) left <= (left == 0 ? win_burstcount : left) - 8'd1;
            if (last) begin whose[next] <= user; next <= next + 4'd1; end
            if (win_writeresponsevalid) first <= first + 4'd1;
            writes <= writes + 5'(last) - 5'(win_writeresponsevalid);
            reads <= reads + (user == GFX && gfx_read && !win_waitrequest ? 9'(gfx_burstcount) : 9'd0) - 9'(gfx_readdatavalid);
            if (free)
                case (user)
                    CAPTURE:
                        if (disk == NONE && req && !done && grant_valid) begin
                            if (reads == 0) begin user <= DISK; disk <= COMMAND; end
                        end else if (gfx_wants && disk == NONE) user <= GFX;
                    // It goes on while nobody else waits.
                    GFX: if (cap_write || req || !(gfx_read || gfx_write)) user <= CAPTURE;
                    default: begin user <= CAPTURE; disk <= we ? WRITING : READING; end
                endcase
            if (disk == READING && win_readdatavalid) begin disk <= NONE; done <= 1'b1; end
            if (disk == WRITING && disk_written) begin disk <= NONE; done <= 1'b1; end
        end
    always_ff @(posedge clk) if (win_readdatavalid) rdata <= win_readdata;
    wire unused = &{1'b0, grant_base[11:0]};
endmodule
