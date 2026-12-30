// SPDX-License-Identifier: GPL-3.0-or-later
// The CD32's save memory, amiga_save_memory and the window's master as the board has them.
// save_tb.cpp is the processor on the I2C lines, the CD's link and the host's memory.
module save_top (
    input  logic         clk, rst, held, scl, sda_i,
    output logic         sda_o, busy, idle,
    input  logic         grant_valid,
    // The CD's link.
    input  logic         cd_req, cd_we,
    input  logic [27:4]  cd_addr,
    input  logic [127:0] cd_wdata,
    output logic         cd_done,
    output logic [127:0] rdata,
    // The host's memory.
    output logic [31:0]  win_address,
    output logic         win_read, win_write,
    output logic [127:0] win_writedata,
    output logic [15:0]  win_byteenable,
    input  logic         win_waitrequest,
    input  logic [127:0] win_readdata,
    input  logic         win_readdatavalid, win_writeresponsevalid
);
    logic         nv_we, nv_idle, nv_changed, req, we, done;
    logic [9:0]   nv_addr;
    logic [7:0]   nv_wdata, nv_rdata;
    logic [1:0]   user_req, user_we, user_done;
    logic [1:0][27:4]  user_addr;
    logic [1:0][127:0] user_wdata;
    logic [27:4]  addr;
    logic [15:0]  be;
    logic [127:0] wdata;
    assign user_req[0] = cd_req; assign user_we[0] = cd_we; assign user_addr[0] = cd_addr;
    assign user_wdata[0] = cd_wdata; assign cd_done = user_done[0];
    eeprom_24c08 eeprom (.clk, .rst(held), .scl, .sda_i, .sda_o, .host_we(nv_we), .host_addr(nv_addr),
        .host_wdata(nv_wdata), .rdata(nv_rdata), .idle(nv_idle), .changed(nv_changed));
    amiga_save_memory save_memory (.clk, .rst, .held, .busy, .nv_we, .nv_addr, .nv_wdata, .nv_rdata, .nv_idle, .nv_changed,
        .req(user_req[1]), .we(user_we[1]), .addr(user_addr[1]), .wdata(user_wdata[1]), .done(user_done[1]), .rdata);
    amiga_window_share share (.clk, .rst, .user_req, .user_we, .user_addr, .user_be('1), .user_wdata, .user_done,
        .req, .we, .addr, .be, .wdata, .done);
    amiga_window window (.clk, .reset_n(!rst), .grant_valid, .grant_base(32'h8000_0000), .cap_address('0), .cap_burstcount(8'd1),
        .cap_write(1'b0), .cap_writedata('0), .cap_byteenable('0), .cap_waitrequest(), .cap_writeresponsevalid(),
        .req, .we, .addr, .be, .wdata, .done, .rdata, .idle, .gfx_address('0), .gfx_burstcount(7'd1), .gfx_read(1'b0), .gfx_write(1'b0), .gfx_writedata('0),
        .gfx_byteenable('0), .gfx_waitrequest(), .gfx_readdatavalid(), .gfx_writeresponsevalid(), .win_address, .win_burstcount(), .win_read, .win_write,
        .win_writedata, .win_byteenable, .win_waitrequest, .win_readdata, .win_readdatavalid, .win_writeresponsevalid);
endmodule
