// SPDX-License-Identifier: GPL-3.0-or-later
// The disks between the host's Disk operations, the drives' memory ports and
// the master into the host's memory, which they share with a capture.
module disks_top (
    input  logic         clk, reset_n,
    input  logic         request,
    input  logic [6:0]   opcode,
    input  logic [7:0]   index,
    input  logic [15:0]  argument,
    output logic         response_valid, response_error,
    output logic [15:0]  response_data,
    input  logic         held, grant_valid,
    input  logic [31:0]  grant_base,
    output logic [2:0]   present, frozen,
    output logic [31:0]  sectors,
    output logic [15:0]  cylinders,
    output logic [4:0]   heads,
    output logic [5:0]   spt,
    output logic [1:0]   protect,
    input  logic         hard_fenced,
    input  logic [1:0]   writing,
    input  logic         disk_req, disk_we,
    input  logic [27:0]  disk_lba,
    output logic         disk_done, disk_error,
    output logic [7:0]   buf_addr,
    output logic         buf_we,
    output logic [15:0]  buf_wdata,
    input  logic [15:0]  buf_rdata,
    input  logic [1:0]   drive_req, drive_we,
    input  logic [20:0]  drive_addr [2],
    input  logic [15:0]  drive_wdata [2],
    output logic [1:0]   drive_ack,
    output logic [15:0]  drive_rdata,
    input  logic [31:0]  cap_address,
    input  logic [7:0]   cap_burstcount,
    input  logic         cap_write,
    input  logic [127:0] cap_writedata,
    input  logic [15:0]  cap_byteenable,
    output logic         cap_waitrequest, cap_writeresponsevalid, idle,
    output logic [31:0]  win_address,
    output logic [7:0]   win_burstcount,
    output logic         win_read, win_write,
    output logic [127:0] win_writedata,
    output logic [15:0]  win_byteenable,
    input  logic         win_waitrequest,
    input  logic [127:0] win_readdata,
    input  logic         win_readdatavalid, win_writeresponsevalid
);
    logic [2:0]   verify, verify_done;
    logic         verify_ok, hard_busy, hard_written, req, we, done;
    logic [1:0]   raw;
    logic [31:0]  crc [2];
    logic [27:4]  addr;
    logic [15:0]  be;
    logic [127:0] wdata, rdata;
    amiga_disks disks (.*, .rst(!reset_n), .fenced({~writing, hard_fenced}),
        .busy({drive_req & drive_we, hard_busy}), .written({drive_ack & drive_we, hard_written}));
    amiga_disk_link link (.*, .rst(!reset_n));
    amiga_window window (.*, .gfx_address('0), .gfx_burstcount(7'd1), .gfx_read(1'b0), .gfx_write(1'b0), .gfx_writedata('0),
        .gfx_byteenable('0), .gfx_waitrequest(), .gfx_readdatavalid(), .gfx_writeresponsevalid());
endmodule
