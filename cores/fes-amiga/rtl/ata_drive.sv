// SPDX-License-Identifier: GPL-3.0-or-later
// An ATA hard disk, device 0 of an Amiga's IDE port, whose sectors come from
// whoever is on the other side: the host's disk image on the DE25, a file in
// simulation. The A600's and A1200's Gayle drive it, and so does the disk
// controller that zorro.sv gives the machines without one.
//
// Commands: IDENTIFY DEVICE, READ/WRITE SECTORS, READ/WRITE MULTIPLE with SET
// MULTIPLE MODE, READ VERIFY, INITIALIZE DEVICE PARAMETERS, RECALIBRATE, SEEK,
// EXECUTE DEVICE DIAGNOSTIC, SET FEATURES, FLUSH CACHE and the power commands.
// Anything else aborts. Addresses are CHS in the current translation or LBA28.
// Transfers are PIO. There is no seek or rotation time.
//
// The Amiga wires the port with its bytes crossed: IDE's D7..D0 are the
// 68000's D15..D8. So the first byte of a sector is the one at the even
// address, and every register but the data register is on the upper byte. This
// port is the 68000's side of that crossing.
//
// ide_rd and ide_wr are levels, never both high, with two clocks or more
// between them. cs_n, addr and wdata hold while one is high. A write is taken
// at the rise; read data is there a clock later, and moves on after the fall.
//
// The buffer holds a whole block of READ or WRITE MULTIPLE, so a block that
// has begun never waits. A write is reported done only when its sectors have
// arrived on the other side.
//
// Device 1 is absent: its status reads 0. Without a disk nothing drives the
// port, and IDE's pull-down on D7 is all that a program sees.
module ata_drive (
    input  logic        clk, rst,         // rst: the machine's; it forgets a command in progress
    // IDE port.
    input  logic [1:0]  ide_cs_n,         // {control block, command block}
    input  logic [2:0]  ide_addr,
    input  logic        ide_rd, ide_wr,
    input  logic [15:0] ide_wdata,
    output logic [15:0] ide_rdata,
    output logic        ide_irq,
    output logic        led,
    // The disk. It only changes while the machine is in reset.
    input  logic        present,
    input  logic [31:0] sectors,
    input  logic [15:0] cylinders,
    input  logic [4:0]  heads,
    input  logic [5:0]  spt,
    // One sector at a time: req holds until done, which lasts one clock. In
    // between, the other side reads or fills the sector's 256 words. buf_rdata
    // follows buf_addr by a clock. The first byte of the sector is in the upper
    // half of word 0.
    output logic        disk_req, disk_we,
    output logic [27:0] disk_lba,
    input  logic        disk_done, disk_error,
    input  logic [7:0]  buf_addr,
    input  logic        buf_we,
    input  logic [15:0] buf_wdata,
    output logic [15:0] buf_rdata,
    // While frozen, no sector is written: a block waits with BSY set. fenced says
    // that none is on its way any more.
    input  logic        frozen,
    output logic        fenced
);
    localparam logic [7:0] ABRT = 8'h04, IDNF = 8'h10, UNC = 8'h40;
    localparam logic [4:0] MAX_MULTIPLE = 5'd16;

    // Task file. -------------------------------------------------------------------
    logic [7:0] error, count, number, features;
    logic [15:0] cylinder;
    logic [7:0] device;                   // {1, LBA, 1, DEV, head}
    logic [7:0] command;
    logic       nien, srst, busy, drq, err, irq;
    logic [4:0] multiple, log_heads;      // sectors per block; the current translation
    logic [5:0] log_spt;
    wire        lba_mode = device[6], device1 = device[4];
    wire [7:0]  status = device1 ? 8'h00 : {busy, !busy, 1'b0, !busy, drq && !busy, 2'b00, err};
    assign ide_irq = irq && !nien && !device1 && present;
    assign led = present && (busy || drq);

    // Buffer: 16 sectors of 256 words. --------------------------------------------
    // One port writes and one reads, which block RAM can do everywhere. The program and
    // the disk take turns: the disk's side works in MOVE and IDENTIFY, with BSY set.
    logic [15:0] store [4096];
    logic [11:0] pointer;                 // the program's word in the block
    logic [3:0]  slot;                    // the sector the disk works on
    logic [15:0] store_q, wdata_q;
    logic [7:0]  ident;
    logic        data_wr;                 // the program's word goes in
    logic [15:0] ident_word;
    logic        ident_we, moving;
    wire         store_we   = data_wr || ident_we || (buf_we && disk_req && !disk_we);
    wire [11:0]  store_to   = data_wr ? pointer : {slot, ident_we ? ident : buf_addr};
    wire [15:0]  store_d    = data_wr ? wdata_q : ident_we ? {ident_word[7:0], ident_word[15:8]} : buf_wdata;
    wire [11:0]  store_from = moving ? {slot, buf_addr} : pointer;
    always_ff @(posedge clk) begin
        if (store_we) store[store_to] <= store_d;
        store_q <= store[store_from];
    end
    assign buf_rdata = store_q;

    // Port. -------------------------------------------------------------------------
    logic rd_q, wr_q;
    wire  command_block = !ide_cs_n[0] && ide_cs_n[1];
    wire  control_block = ide_cs_n[0] && !ide_cs_n[1];
    wire  rd_end = rd_q && !ide_rd, wr_start = ide_wr && !wr_q;
    wire  data_port = command_block && ide_addr == 3'd0;
    logic rd_data, rd_status;             // what the read that is ending was
    always_ff @(posedge clk) begin
        rd_q <= ide_rd && !rst;
        wr_q <= ide_wr;
        if (ide_rd) begin
            rd_data   <= data_port && drq && !busy && !device1;
            rd_status <= command_block && ide_addr == 3'd7 && !device1;
        end
    end

    logic [7:0] register;
    always_comb begin
        case (ide_addr)
            3'd1:    register = error;
            3'd2:    register = count;
            3'd3:    register = number;
            3'd4:    register = cylinder[7:0];
            3'd5:    register = cylinder[15:8];
            3'd6:    register = device;
            default: register = status;
        endcase
        if (!present)                              ide_rdata = 16'h7FFF;
        else if (data_port)                        ide_rdata = store_q;
        else if (command_block)                    ide_rdata = {register, 8'hFF};
        else if (control_block && ide_addr == 3'd6) ide_rdata = {status, 8'hFF};
        else                                       ide_rdata = 16'h7FFF;
    end

    // Commands. -----------------------------------------------------------------------
    typedef enum logic [3:0] {
        IDLE, DECODE, TRACK, START, CHECK, MOVE, NEXT, READ, WRITE, IDENTIFY, FINISH, RESET
    } state_t;
    state_t      state;
    logic        writing, moves;          // moves: data goes over the port
    logic [8:0]  left;                    // sectors after this block
    logic [4:0]  block, in_block;         // its length; sectors done of it
    logic [27:0] lba;
    logic        advance;                 // the task file still shows the sector before
    logic [20:0] track;
    logic        first;                   // no interrupt before a write's first block
    logic [9:0]  settle;

    wire [8:0]  total  = count == 8'd0 ? 9'd256 : {1'b0, count};
    wire [4:0]  most   = (command == 8'hC4 || command == 8'hC5) ? multiple : 5'd1;
    wire [4:0]  length = left < {4'd0, most} ? left[4:0] : most;
    wire        last_word = pointer[7:0] == 8'hFF && {1'b0, pointer[11:8]} == block - 5'd1;

    logic started;                        // a request that is out finishes, frozen or not
    assign moving   = state == MOVE;
    assign disk_req = state == MOVE && !(writing && frozen && !started);
    assign disk_we  = writing;
    assign disk_lba = lba;
    logic reset_due;                      // SRST came, and waits for that request
    assign fenced = frozen && !(state == MOVE && writing && started);

    // The task file moves on by one sector.
    task automatic step_address;
        if (lba_mode) {device[3:0], cylinder, number} <= {device[3:0], cylinder, number} + 28'd1;
        else if (number[5:0] < log_spt) number <= number + 8'd1;
        else begin
            number <= 8'd1;
            if ({1'b0, device[3:0]} + 5'd1 < log_heads) device[3:0] <= device[3:0] + 4'd1;
            else begin device[3:0] <= 4'd0; cylinder <= cylinder + 16'd1; end
        end
    endtask

    task automatic finish(input logic [7:0] why);
        busy <= 1'b0; drq <= 1'b0; irq <= 1'b1; err <= why != 8'd0; error <= why;
        state <= IDLE;
    endtask

    task automatic signature;
        error <= 8'h01; count <= 8'h01; number <= 8'h01; cylinder <= 16'h0000; device <= 8'hA0;
    endtask

    always_ff @(posedge clk) begin
        data_wr  <= 1'b0;
        ident_we <= 1'b0;
        if (data_wr) pointer <= pointer + 12'd1;
        if (rst || !present) begin
            signature();
            {nien, srst, drq, err, irq} <= '0;
            busy <= 1'b1; settle <= '0; state <= RESET;
            {features, command, multiple} <= '0;
            {log_heads, log_spt} <= {heads, spt};
            {writing, moves, advance, first, started, reset_due, slot, pointer} <= '0;
            {left, block, in_block, lba, track, ident} <= '0;
        end else begin
            if (rd_end && rd_status) irq <= 1'b0;

            case (state)
                IDLE: ;

                DECODE: begin
                    left <= total; advance <= 1'b0; first <= 1'b1;
                    writing <= 1'b0; moves <= 1'b1;
                    state <= TRACK;
                    casez (command)
                        8'h20, 8'h21: ;
                        8'h30, 8'h31: writing <= 1'b1;
                        8'h40, 8'h41: moves <= 1'b0;
                        8'hC4: if (multiple == 5'd0) finish(ABRT);
                        8'hC5: if (multiple == 5'd0) finish(ABRT); else writing <= 1'b1;
                        8'h7?: begin moves <= 1'b0; left <= 9'd1; end             // SEEK
                        8'h1?: begin                                              // RECALIBRATE
                            cylinder <= 16'd0;
                            finish(8'h00);
                        end
                        8'h90: begin signature(); device[4] <= device[4]; finish(8'h00); error <= 8'h01; end
                        8'h91: begin
                            if (count[5:0] == 6'd0 || count[7:6] != 2'd0) finish(ABRT);
                            else begin
                                log_spt <= count[5:0]; log_heads <= {1'b0, device[3:0]} + 5'd1;
                                finish(8'h00);
                            end
                        end
                        8'hC6: begin
                            if (count > {3'd0, MAX_MULTIPLE} || (count & (count - 8'd1)) != 8'd0) finish(ABRT);
                            else begin multiple <= count[4:0]; finish(8'h00); end
                        end
                        8'hEC: begin ident <= 8'd0; slot <= 4'd0; ident_we <= 1'b1; state <= IDENTIFY; end
                        // Read-ahead, write cache and PIO modes make no difference here.
                        8'hEF: finish(features inside {8'h02, 8'h82, 8'hAA, 8'h55, 8'h66, 8'hCC} ||
                                      (features == 8'h03 && count[7:4] == 4'd0) ? 8'h00 : ABRT);
                        8'hE0, 8'hE1, 8'hE2, 8'hE3, 8'hE6, 8'hE7,                 // power, FLUSH CACHE
                        8'h94, 8'h95, 8'h96, 8'h97, 8'h99: finish(8'h00);
                        8'hE5, 8'h98: begin count <= 8'hFF; finish(8'h00); end    // it is always active
                        default: finish(ABRT);
                    endcase
                end

                // The sector's number, one multiplication a clock.
                TRACK: begin
                    track <= 21'(cylinder * log_heads) + {17'd0, device[3:0]};
                    if (!lba_mode && (number == 8'd0 || number > {2'd0, log_spt} ||
                                      {1'b0, device[3:0]} >= log_heads)) finish(IDNF);
                    else state <= START;
                end
                START: begin
                    lba <= lba_mode ? {device[3:0], cylinder, number}
                                    : 28'(track * log_spt) + {20'd0, number - 8'd1};
                    state <= CHECK;
                    if (command[7:4] == 4'h7) finish(8'h00);
                end

                // Before every block. A write gets its data first.
                CHECK: begin
                    block <= length; in_block <= 5'd0; slot <= 4'd0; pointer <= 12'd0;
                    if (left == 9'd0) finish(8'h00);
                    else if (writing) begin
                        busy <= 1'b0; drq <= 1'b1; irq <= !first; first <= 1'b0;
                        state <= WRITE;
                    end else state <= MOVE;
                end

                MOVE: begin
                    if (advance) begin step_address(); advance <= 1'b0; end
                    if ({4'd0, lba} >= sectors) finish(IDNF);
                    else if (!moves) state <= NEXT;
                    else begin
                        if (disk_req) started <= 1'b1;
                        if (disk_req && disk_done) begin
                            started <= 1'b0;
                            if (disk_error) finish(writing ? ABRT : UNC);
                            else state <= NEXT;
                        end
                    end
                end
                NEXT: begin
                    advance <= 1'b1;
                    lba <= lba + 28'd1; left <= left - 9'd1; count <= count - 8'd1;
                    slot <= slot + 4'd1; in_block <= in_block + 5'd1;
                    if (in_block + 5'd1 != block) state <= MOVE;
                    else if (writing || !moves) state <= CHECK;
                    else begin busy <= 1'b0; drq <= 1'b1; irq <= 1'b1; state <= READ; end
                end

                READ: if (rd_end && rd_data) begin
                    pointer <= pointer + 12'd1;
                    if (last_word) begin
                        drq <= 1'b0;
                        // The last block needs no other interrupt.
                        if (left == 9'd0 || command == 8'hEC) state <= IDLE;
                        else begin busy <= 1'b1; state <= CHECK; end
                    end
                end
                WRITE: if (data_wr && last_word) begin drq <= 1'b0; busy <= 1'b1; state <= MOVE; end

                IDENTIFY: begin
                    ident_we <= ident != 8'hFF;
                    ident <= ident + 8'd1;
                    if (ident == 8'hFF) begin
                        pointer <= 12'd0; block <= 5'd1;
                        busy <= 1'b0; drq <= 1'b1; irq <= 1'b1; state <= READ;
                    end
                end

                // SRST and power-on: BSY for a few microseconds.
                RESET: if (!srst) begin
                    settle <= settle + 10'd1;
                    if (&settle) begin busy <= 1'b0; state <= IDLE; end
                end
                default: state <= IDLE;
            endcase

            // SRST. A sector that is on its way still arrives, and nothing after it.
            if (reset_due && !(disk_req && !disk_done)) begin
                signature();
                {drq, err, irq} <= '0;
                {writing, started, multiple, reset_due} <= '0;
                busy <= 1'b1; settle <= '0; state <= RESET;
            end

            if (wr_start) begin
                if (control_block && ide_addr == 3'd6) begin
                    nien <= ide_wdata[9];
                    srst <= ide_wdata[10];
                    if (ide_wdata[10]) reset_due <= 1'b1;
                end else if (command_block && ide_addr == 3'd0) begin
                    if (drq && !busy && writing && !device1) begin data_wr <= 1'b1; wdata_q <= ide_wdata; end
                end else if (command_block && !busy) begin
                    case (ide_addr)
                        3'd1: features <= ide_wdata[15:8];
                        3'd2: count <= ide_wdata[15:8];
                        3'd3: number <= ide_wdata[15:8];
                        3'd4: cylinder[7:0] <= ide_wdata[15:8];
                        3'd5: cylinder[15:8] <= ide_wdata[15:8];
                        3'd6: device <= ide_wdata[15:8] | 8'hA0;
                        default: if (!device1 || ide_wdata[15:8] == 8'h90) begin
                            command <= ide_wdata[15:8];
                            busy <= 1'b1; drq <= 1'b0; err <= 1'b0; irq <= 1'b0;
                            state <= DECODE;
                        end
                    endcase
                end
            end
        end
    end

    // IDENTIFY DEVICE, in IDE's byte order. The strings have their first
    // character in the upper byte.
    localparam logic [20*8-1:0] SERIAL   = "FES0000000001       ";
    localparam logic [8*8-1:0]  REVISION = "1.0     ";
    localparam logic [40*8-1:0] MODEL    = "FES Amiga hard disk                     ";
    wire [20:0] log_cylinder_size = 21'(log_heads * log_spt);
    logic [31:0] capacity;                // of the current translation: cylinders are the disk's
    always_ff @(posedge clk) capacity <= 32'(cylinders * log_cylinder_size);
    always_comb begin
        ident_word = 16'h0000;
        case (ident) inside
            8'd0:  ident_word = 16'h0040;                         // a fixed disk
            8'd1:  ident_word = cylinders;
            8'd3:  ident_word = {11'd0, heads};
            8'd4:  ident_word = {1'b0, spt, 9'd0};                // bytes in a track
            8'd5:  ident_word = 16'd512;
            8'd6:  ident_word = {10'd0, spt};
            [8'd10:8'd19]: ident_word = SERIAL[16 * (8'd19 - ident) +: 16];
            8'd20: ident_word = 16'd3;                            // a buffer that reads ahead
            8'd21: ident_word = 16'd16;
            [8'd23:8'd26]: ident_word = REVISION[16 * (8'd26 - ident) +: 16];
            [8'd27:8'd46]: ident_word = MODEL[16 * (8'd46 - ident) +: 16];
            8'd47: ident_word = {8'h80, 3'd0, MAX_MULTIPLE};
            8'd49: ident_word = 16'h0200;                         // LBA, no DMA
            8'd51: ident_word = 16'h0200;                         // PIO mode 2
            8'd53: ident_word = 16'h0001;                         // words 54 to 58 are valid
            8'd54: ident_word = cylinders;
            8'd55: ident_word = {11'd0, log_heads};
            8'd56: ident_word = {10'd0, log_spt};
            8'd57: ident_word = capacity[15:0];
            8'd58: ident_word = capacity[31:16];
            8'd59: ident_word = {7'd0, multiple != 5'd0, 3'd0, multiple};
            8'd60: ident_word = sectors[15:0];
            8'd61: ident_word = sectors[31:16];
            8'd80: ident_word = 16'h001E;                         // ATA-1 to ATA-4
            8'd82, 8'd85: ident_word = 16'h0000;
            8'd83, 8'd84, 8'd87: ident_word = 16'h4000;
            default: ;
        endcase
    end
endmodule
