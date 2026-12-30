// SPDX-License-Identifier: GPL-3.0-or-later
// The graphics board from the processor's port to the host's memory, with the choice of picture and the shared master.
module graphics_top (
    input  logic         clk, fast_clk, rst, hold,
    input  logic         req, we,
    input  logic [26:0]  addr,
    input  logic [1:0]   size,
    input  logic [31:0]  wdata,
    output logic         ack,
    output logic [31:0]  rdata,
    output logic         idle, show,
    // What fes_de25_raw_capture_dyn does.
    input  logic         vsync,
    input  logic [63:0]  clocks,
    input  logic [27:0]  s_address,
    input  logic [7:0]   s_burstcount,
    input  logic         s_write,
    input  logic [127:0] s_writedata,
    input  logic [15:0]  s_byteenable,
    output logic         s_waitrequest,
    // The disks.
    input  logic         disk_req, disk_we,
    input  logic [27:4]  disk_addr,
    input  logic [127:0] disk_wdata,
    output logic         disk_done,
    output logic [127:0] disk_rdata,
    output logic [31:0]  win_address,
    output logic [7:0]   win_burstcount,
    output logic         win_read, win_write,
    output logic [127:0] win_writedata,
    output logic [15:0]  win_byteenable,
    input  logic         win_waitrequest,
    input  logic [127:0] win_readdata,
    input  logic         win_readdatavalid, win_writeresponsevalid
);
    logic         e_valid, e_read, e_take, answer, working, changed, seen, m_write, m_waitrequest;
    logic [26:4]  e_addr, gfx_address;
    logic [15:0]  e_be, gfx_byteenable, stride, m_byteenable;
    logic [127:0] e_data, answer_data, gfx_writedata, m_writedata;
    logic [6:0]   gfx_burstcount;
    logic         gfx_read, gfx_write, gfx_waitrequest, gfx_readdatavalid, gfx_writeresponsevalid;
    logic [26:0]  start;
    logic [27:0]  m_address;
    logic [7:0]   m_burstcount;
    gfx_port port (.*, .status(31'h1234_0001));
    gfx_board board (.*, .reset_n(!rst), .board_off(1'b0), .m_address(gfx_address), .m_burstcount(gfx_burstcount),
        .m_read(gfx_read), .m_write(gfx_write), .m_writedata(gfx_writedata), .m_byteenable(gfx_byteenable),
        .m_waitrequest(gfx_waitrequest), .m_readdata(win_readdata), .m_readdatavalid(gfx_readdatavalid),
        .m_writeresponsevalid(gfx_writeresponsevalid));
    amiga_screen screen (.*, .reset(rst));
    amiga_window window (.clk, .reset_n(!rst), .grant_valid(1'b1), .grant_base(32'h8000_0000),
        .cap_address(32'h8000_0000 + {m_address, 4'd0}), .cap_burstcount(m_burstcount), .cap_write(m_write),
        .cap_writedata(m_writedata), .cap_byteenable(m_byteenable), .cap_waitrequest(m_waitrequest),
        .cap_writeresponsevalid(), .req(disk_req), .we(disk_we), .addr(disk_addr), .be('1), .wdata(disk_wdata),
        .done(disk_done), .rdata(disk_rdata), .idle(), .gfx_address, .gfx_burstcount, .gfx_read, .gfx_write,
        .gfx_writedata, .gfx_byteenable, .gfx_waitrequest, .gfx_readdatavalid, .gfx_writeresponsevalid, .win_address,
        .win_burstcount, .win_read, .win_write, .win_writedata, .win_byteenable, .win_waitrequest, .win_readdata,
        .win_readdatavalid, .win_writeresponsevalid);
endmodule
