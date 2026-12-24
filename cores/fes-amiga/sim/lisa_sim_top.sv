// SPDX-License-Identifier: GPL-3.0-or-later
// Lisa beside an ECS Denise on the same bus.
module lisa_sim_top
    import amiga_pkg::*;
(
    input  logic        clk, rst,
    input  logic [2:0]  phase,
    input  logic [8:1]  rga,
    input  logic        rga_we, rga_dma, clx_read,
    input  logic [15:0] cdb,
    input  logic [63:0] fetch,
    output logic [23:0] rgb,
    output logic [15:0] dout,
    output logic [11:0] denise_rgb,
    output logic [15:0] denise_dout
);
    lisa lisa (.clk, .rst, .phase, .rga, .rga_we, .rga_dma, .clx_read, .cdb, .fetch, .reg_dout(dout),
               .joy0_n(4'hF), .joy1_n(4'hF), .rgb);
    denise denise (.clk, .rst, .chipset(ECS), .phase, .rga, .rga_we, .clx_read, .cdb, .reg_dout(denise_dout),
                   .joy0_n(4'hF), .joy1_n(4'hF), .rgb(denise_rgb));
endmodule
