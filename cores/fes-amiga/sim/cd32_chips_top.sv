// SPDX-License-Identifier: GPL-3.0-or-later
// What a CD32 has beside an A1200, on its own: Akiko, the drive, the save memory and a
// pad. cd32_chips_tb.cpp is the processor, the chip memory and the disc.
module cd32_chips_top (
    input  logic        clk, rst,
    input  logic        sel, rw,
    input  logic [5:2]  addr,
    input  logic [3:0]  be,
    input  logic [31:0] wdata,
    output logic [31:0] rdata,
    output logic        int2_n,
    output logic        dma_req, dma_we,
    output logic [20:2] dma_addr,
    output logic [31:0] dma_wdata,
    output logic [3:0]  dma_be,
    input  logic        dma_ack,
    input  logic [31:0] dma_rdata,
    input  logic        disc,
    input  logic [6:0]  first_track, last_track,
    output logic [6:0]  toc_track,
    input  logic [23:0] toc_data,
    output logic        read_start, read_stop,
    output logic [19:0] read_from,
    input  logic        word_valid,
    input  logic [31:0] word,
    output logic        word_take,
    input  logic        read_error,
    output logic signed [15:0] audio_l, audio_r,
    output logic        led,
    input  logic        host_we,
    input  logic [9:0]  host_addr,
    input  logic [7:0]  host_wdata,
    output logic [7:0]  host_rdata,
    output logic        idle, changed,
    input  logic [6:0]  buttons,
    input  logic        pin5_low, pin6_out, pin6,
    output logic        fire_n, pin9
);
    logic        tx_valid, tx_ready, rx_valid, rx_ready, sec_open, sec_valid, sec_ready, sec_idle, sub_valid, scl, sda_akiko, sda_memory;
    logic [7:0]  tx_data, rx_data;
    logic [31:0] sec_data;
    akiko chip (.*, .scl_o(scl), .sda_o(sda_akiko), .sda_i(sda_memory));
    // 800 kHz makes a sector's time short, and a seek's millisecond too.
    cd32_drive #(.CLOCK_HZ(800_000), .SEEK_MS(2)) drive (.*);
    eeprom_24c08 memory (.clk, .rst, .scl, .sda_i(sda_akiko && sda_memory), .sda_o(sda_memory), .host_we, .host_addr,
        .host_wdata, .rdata(host_rdata), .idle, .changed);
    cd32_pad pad (.*);
endmodule
