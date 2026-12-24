// SPDX-License-Identifier: GPL-3.0-or-later
// Two Zorro II boards for the machine's expansion port: fast RAM, and a hard
// disk controller with a boot ROM for the Amigas that have no IDE port. Both
// configure themselves (AUTOCONFIG), so the operating system finds them, puts
// them where it likes and starts from the disk.
//
//   Fast RAM      2, 4 or 8 MiB, no wait states. It is not on the chip bus, so
//                 nothing the chips do slows a program in it.
//   Controller    64 KiB:  0000-7FFF  boot ROM and driver (../diskrom)
//                          8000-9FFF  ATA registers, laid out as in the A600 and
//                                     A1200: A12 picks the control block, A4..A2
//                                     the register, bytes at even addresses
//                          C000       bit 15 reads the drive's interrupt and
//                                     writes its enable, which RESET clears
//
// A board that isn't there is skipped. The manufacturer number is 2011, which
// Commodore set aside for boards that aren't sold.
module zorro (
    input  logic        clk, rst,         // rst: the machine's, or the RESET instruction
    input  logic [2:0]  phase,
    // What is fitted. Changes only in reset.
    input  logic [1:0]  fast_ram,         // none, 2, 4, 8 MiB
    input  logic        disk,
    // The CPU's bus.
    input  logic [23:1] cpu_addr,
    input  logic        cpu_as_n, cpu_uds_n, cpu_lds_n, cpu_rw,
    input  logic [15:0] cpu_dout,
    // The machine's expansion port.
    output logic        exp_sel, exp_ready,
    output logic [15:0] exp_rdata,
    output logic        exp_int2_n,
    // Fast RAM: 8 MiB. The timing is that of the machine's ROM port: a request
    // lasts one clock, in phase 5, and the data of a read is used from the clock
    // edge that ends the next phase 1 until the next request.
    output logic        fast_req, fast_we,
    output logic [1:0]  fast_be,
    output logic [22:1] fast_addr,
    output logic [15:0] fast_wdata,
    input  logic [15:0] fast_rdata,
    // The drive (ata_drive.sv).
    output logic [1:0]  ide_cs_n,
    output logic [2:0]  ide_addr,
    output logic        ide_rd, ide_wr,
    output logic [15:0] ide_wdata,
    input  logic [15:0] ide_rdata,
    input  logic        ide_irq
);
    localparam logic [15:0] MANUFACTURER = 16'd2011;
    localparam logic [7:0]  RAM_PRODUCT = 8'd80, DISK_PRODUCT = 8'd81;

    wire strobe = !cpu_as_n && !(cpu_uds_n && cpu_lds_n);

    // Configuration. ------------------------------------------------------------------
    // The first board without an address answers at E80000.
    logic       ram_done, disk_done;      // has its address, or was told to be quiet
    logic       ram_on, disk_on;
    logic [3:0] ram_base;                 // A23..A20
    logic [7:0] disk_base;                // A23..A16
    logic [3:0] low;                      // A19..A16, which is written first
    logic       set, quiet;               // takes effect when the bus cycle ends
    wire ram_turn  = fast_ram != 2'd0 && !ram_done;
    wire disk_turn = disk && !disk_done && !ram_turn;
    wire config_space = cpu_addr[23:16] == 8'hE8 && (ram_turn || disk_turn);

    // Registers of one nibble on D15..D12. All but the first two read inverted.
    logic [2:0] size;
    always_comb
        case (fast_ram)
            2'd1:    size = 3'b110;
            2'd2:    size = 3'b111;
            default: size = 3'b000;
        endcase
    wire [7:0]  kind    = ram_turn ? {5'b11100, size} : 8'b1101_0001;
    wire [7:0]  product = ram_turn ? RAM_PRODUCT : DISK_PRODUCT;
    wire [7:0]  flags   = ram_turn ? 8'h80 : 8'h00;        // wants to be in the 8 MiB space
    wire [15:0] vector  = ram_turn ? 16'h0000 : 16'h0010;  // the ROM's DiagArea
    logic [3:0] nibble;
    always_comb
        case (cpu_addr[7:1])
            7'h00: nibble = kind[7:4];
            7'h01: nibble = kind[3:0];
            7'h02: nibble = ~product[7:4];
            7'h03: nibble = ~product[3:0];
            7'h04: nibble = ~flags[7:4];
            7'h05: nibble = ~flags[3:0];
            7'h08: nibble = ~MANUFACTURER[15:12];
            7'h09: nibble = ~MANUFACTURER[11:8];
            7'h0A: nibble = ~MANUFACTURER[7:4];
            7'h0B: nibble = ~MANUFACTURER[3:0];
            7'h14: nibble = ~vector[15:12];
            7'h15: nibble = ~vector[11:8];
            7'h16: nibble = ~vector[7:4];
            7'h17: nibble = ~vector[3:0];
            7'h20, 7'h21: nibble = 4'h0;                   // no interrupt pending
            default: nibble = 4'hF;
        endcase

    always_ff @(posedge clk)
        if (rst) begin
            {ram_done, disk_done, ram_on, disk_on, set, quiet} <= '0;
            {ram_base, disk_base, low} <= '0;
        end else begin
            if (strobe && !cpu_rw && !cpu_uds_n && config_space)
                case (cpu_addr[7:1])
                    7'h24: begin                            // 48: A23..A20, and the board moves
                        set <= 1'b1;
                        if (ram_turn) ram_base <= cpu_dout[15:12];
                        else          disk_base <= {cpu_dout[15:12], low};
                    end
                    7'h25: low <= cpu_dout[15:12];          // 4A: A19..A16
                    7'h26: quiet <= 1'b1;                   // 4C
                    default: ;
                endcase
            if (cpu_as_n && (set || quiet)) begin
                {set, quiet} <= '0;
                if (ram_turn) {ram_done, ram_on} <= {1'b1, set};
                else          {disk_done, disk_on} <= {1'b1, set};
            end
        end

    // Selection, by address alone. ----------------------------------------------------
    wire [3:0] into = cpu_addr[23:20] - ram_base;
    wire ram_sel  = ram_on && into < (4'd1 << fast_ram);
    wire disk_sel = disk_on && cpu_addr[23:16] == disk_base;
    assign exp_sel   = config_space || ram_sel || disk_sel;
    assign exp_ready = 1'b1;

    // Fast RAM. One access for each half of a TAS. -------------------------------------
    logic read_out, write_out;
    assign fast_be = {!cpu_uds_n, !cpu_lds_n};
    always_ff @(posedge clk) begin
        fast_req <= 1'b0;
        if (rst || cpu_as_n) {read_out, write_out} <= '0;
        else if (phase == 3'd4 && ram_sel && (cpu_rw ? !read_out : strobe && !write_out)) begin
            fast_req <= 1'b1;
            fast_we <= !cpu_rw; fast_addr <= cpu_addr[22:1]; fast_wdata <= cpu_dout;
            if (cpu_rw) read_out <= 1'b1; else write_out <= 1'b1;
        end
    end

    // Controller. ----------------------------------------------------------------------
    logic [15:0] rom_word;
    disk_rom rom (.clk, .addr(cpu_addr[14:1]), .data(rom_word));

    wire ide_space = disk_sel && cpu_addr[15:13] == 3'b100;
    wire irq_space = disk_sel && cpu_addr[15:13] == 3'b110;
    logic irq_enable;
    assign ide_cs_n  = {!(ide_space && cpu_addr[12]), !(ide_space && !cpu_addr[12])};
    assign ide_addr  = cpu_addr[4:2];
    assign ide_rd    = ide_space && strobe && cpu_rw;
    assign ide_wr    = ide_space && strobe && !cpu_rw;
    assign ide_wdata = cpu_dout;
    assign exp_int2_n = !(irq_enable && ide_irq);
    always_ff @(posedge clk)
        if (rst) irq_enable <= 1'b0;
        else if (irq_space && !cpu_as_n && !cpu_rw && !cpu_uds_n) irq_enable <= cpu_dout[15];

    always_comb
        if (config_space)       exp_rdata = {nibble, 12'hFFF};
        else if (ram_sel)       exp_rdata = fast_rdata;
        else if (ide_space)     exp_rdata = ide_rdata;
        else if (irq_space)     exp_rdata = {ide_irq, 15'd0};
        else if (cpu_addr[15])  exp_rdata = 16'hFFFF;
        else                    exp_rdata = rom_word;
endmodule
