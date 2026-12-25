// SPDX-License-Identifier: GPL-3.0-or-later
// amiga_cd_unit and amiga_cd_link as fes_amiga_core has them; cd_tb.cpp is the host and the drive.
module cd_top (
    input  logic         clk, rst,
    input  logic         request,
    input  logic [6:0]   opcode,
    input  logic [7:0]   index,
    input  logic [15:0]  argument,
    output logic         response_valid, response_error,
    output logic [15:0]  response_data,
    output logic         disc,
    output logic [6:0]   first_track, last_track,
    input  logic [6:0]   toc_track,
    output logic [23:0]  toc_data,
    input  logic         read_start, read_stop,
    input  logic [19:0]  read_from,
    output logic         word_valid,
    output logic [31:0]  word,
    input  logic         word_take,
    output logic         read_error,
    output logic         req, we,
    output logic [27:4]  addr,
    output logic [15:0]  be,
    output logic [127:0] wdata,
    input  logic         done,
    input  logic [127:0] rdata
);
    logic ready, busy;
    amiga_cd_unit unit (.*);
    amiga_cd_link link (.*);
endmodule
