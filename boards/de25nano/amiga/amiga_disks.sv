// SPDX-License-Identifier: GPL-3.0-or-later
`include "fes_computer.vh"
`include "fes_de25_ata_paged.vh"
// The host's Disk operations (fes's mister-packages/docs/computer-io.md) for
// the hard disk, unit 0, and the floppies DF0 and DF1, units 1 and 2. This is
// what a unit is and does; amiga_disk_link moves the data.
//
// A disk goes in as Prepare, eight DiskCommit words and Commit. The link then
// checks the image, and the unit is ready. The hard disk changes only while the
// machine is held, a floppy at any time. To save a disk the host freezes it:
// Freeze answers when no write is on its way and none can start.
module amiga_disks
    import amiga_board_pkg::*;
(
    input  logic        clk, rst,
    // From the mailbox: held until the answer, which lasts one clock.
    input  logic        request,
    input  logic [6:0]  opcode,
    input  logic [7:0]  index,
    input  logic [15:0] argument,
    output logic        response_valid, response_error,
    output logic [15:0] response_data,
    input  logic        held,             // the machine is

    output logic [2:0]  present,
    output logic [31:0] sectors,          // the hard disk's size and shape
    output logic [15:0] cylinders,
    output logic [4:0]  heads,
    output logic [5:0]  spt,
    output logic [1:0]  protect,          // the floppies' tab
    output logic [1:0]  raw,              // a floppy's image has raw tracks
    // A new image: checked until done, which lasts one clock.
    output logic [2:0]  verify,
    output logic [31:0] crc [2],
    input  logic [2:0]  verify_done,
    input  logic        verify_ok,        // a floppy's
    // Saving. busy: a write is on its way to the image. written lasts one clock.
    // The hard disk answers frozen with fenced. A frozen floppy is write-protected,
    // so it freezes when its fenced says that no track is being written.
    output logic [2:0]  frozen,
    input  logic [2:0]  fenced, busy, written
);
    localparam logic [15:0] E_INDEX    = 16'(`FES_COMPUTER_ERROR_INVALID_INDEX),
                            E_ARGUMENT = 16'(`FES_COMPUTER_ERROR_INVALID_ARGUMENT),
                            E_STATE    = 16'(`FES_COMPUTER_ERROR_INVALID_STATE);
    // DiskInfo's maximum has 32 bits and stays at the paged disk's 2 GiB. The
    // disk takes more, as fes.fabric.de25-ata-paged-large says in the manifest, and
    // a floppy takes raw tracks, as fes.media.pc-floppy-tracks says there.
    localparam logic [31:0] MIN_BYTES = `FES_DE25_ATA_PAGED_MIN_BYTES, MAX_BYTES = `FES_DE25_ATA_PAGED_MAX_BYTES,
                            ADF_BYTES = {10'd0, ADF_SECTORS, 9'd0},
                            MAX_SECTORS = `FES_DE25_ATA_PAGED_LARGE_MAX_SECTORS;
    typedef enum logic [2:0] {
        EMPTY     = 3'(`FES_COMPUTER_MEDIA_STATE_EMPTY),
        LOADING   = 3'(`FES_COMPUTER_MEDIA_STATE_LOADING),
        READY     = 3'(`FES_COMPUTER_MEDIA_STATE_READY),
        VERIFYING = 3'(`FES_COMPUTER_DISK_STATE_VERIFYING)
    } state_t;
    state_t      state [3];
    logic [2:0]  dirty, bad, saved;
    logic [15:0] epoch [3];
    always_comb
        for (int i = 0; i < 3; i++) begin
            present[i] = state[i] == READY;
            verify[i]  = state[i] == VERIFYING;
        end

    // The next disk's words. They are one unit's at a time: another unit's word 0
    // drops them.
    logic [1:0]  staged_unit;
    logic [3:0]  staged;                  // how many
    logic [31:0] next_sectors, next_crc;
    logic [15:0] next_cylinders;
    logic [4:0]  next_heads;
    logic [5:0]  next_spt;
    logic        next_protect;
    logic [25:0] capacity;                // cylinders * heads * sectors per track

    // The request.
    wire is_info    = opcode == 7'(`FES_COMPUTER_OPCODE_DISK_INFO);
    wire is_control = opcode == 7'(`FES_COMPUTER_OPCODE_DISK_CONTROL);
    wire is_commit  = opcode == 7'(`FES_COMPUTER_OPCODE_DISK_COMMIT);
    wire is_dirty   = opcode == 7'(`FES_COMPUTER_OPCODE_DISK_DIRTY);
    wire [7:0]  which  = is_control ? index : {3'd0, index[7:3]};
    wire        exists = which < 8'd3;
    wire [1:0]  u      = exists ? which[1:0] : 2'd0;
    wire        hard   = u == 2'd0;
    wire        may_change = !hard || held;
    wire [3:0]  have   = staged_unit == u ? staged : 4'd0;

    enum logic [2:0] {IDLE, DRAIN, FENCE, SHAPE, ANSWERED} step;
    logic [2:0] settle;                   // the drive has seen the change

    task automatic answer(input logic error, input logic [15:0] data);
        response_valid <= 1'b1; response_error <= error; response_data <= data;
        step <= ANSWERED;
    endtask

    wire  next_raw = next_sectors[15:0] == {3'd0, TRACKS_SECTORS};
    logic word_ok;                        // the DiskCommit word is one this unit takes
    always_comb
        case (index[2:0])
            3'd0: word_ok = hard || argument inside {{3'd0, ADF_SECTORS}, {3'd0, TRACKS_SECTORS}};
            3'd1: word_ok = !hard ? argument == 16'd0 :
                            {argument, next_sectors[15:0]} >= MIN_BYTES >> 9 &&
                            {argument, next_sectors[15:0]} <= MAX_SECTORS;
            3'd2: word_ok = hard ? argument != 0 // up to FES_DE25_ATA_PAGED_LARGE_MAX_CYLINDERS
                                 : argument == (next_raw ? 16'd84 : 16'd80);
            3'd3: word_ok = hard ? argument != 0 && argument <= 16'(`FES_COMPUTER_ATA_DISK_MAX_HEADS)
                                 : argument == 16'd2;
            3'd4: word_ok = hard ? argument != 0 && argument <= 16'(`FES_COMPUTER_ATA_DISK_MAX_SECTORS_PER_TRACK)
                                 : argument == (next_raw ? 16'd32 : 16'd11);
            // The hard disk's last word is a PC BIOS's business.
            3'd7: word_ok = argument <= (hard ? 16'd3 : 16'd1);
            default: word_ok = 1'b1;
        endcase

    always_ff @(posedge clk) begin
        response_valid <= 1'b0;
        for (int i = 0; i < 3; i++) begin
            if (written[i]) begin dirty[i] <= 1'b1; epoch[i] <= epoch[i] + 16'd1; end
            if (state[i] == VERIFYING && verify_done[i]) begin
                state[i] <= i == 0 || verify_ok ? READY : LOADING;
                bad[i]   <= i != 0 && !verify_ok;
            end
        end
        if (rst) begin
            step <= IDLE; settle <= '0; response_error <= 1'b0; response_data <= '0;
            state <= '{default: EMPTY}; epoch <= '{default: '0}; crc <= '{default: '0};
            {dirty, bad, saved, frozen, protect, raw} <= '0;
            {staged_unit, staged, next_sectors, next_crc, next_cylinders, next_heads, next_spt} <= '0;
            {next_protect, capacity, sectors, cylinders, heads, spt} <= '0;
        end else
            case (step)
                IDLE: if (request) begin
                    settle <= '0;
                    if (is_info) begin
                        if (which >= 8'd8) answer(1'b1, E_INDEX);
                        else if (argument != 0) answer(1'b1, E_ARGUMENT);
                        else if (!exists) answer(1'b0, 16'd0);
                        else
                            case (index[2:0])
                                3'd0: answer(1'b0, hard ? MIN_BYTES[15:0]  : ADF_BYTES[15:0]);
                                3'd1: answer(1'b0, hard ? MIN_BYTES[31:16] : ADF_BYTES[31:16]);
                                3'd2: answer(1'b0, hard ? MAX_BYTES[15:0]  : ADF_BYTES[15:0]);
                                3'd3: answer(1'b0, hard ? MAX_BYTES[31:16] : ADF_BYTES[31:16]);
                                3'd4: answer(1'b0, hard ? 16'(`FES_COMPUTER_ATA_DISK_CHUNK_SECTORS) : 16'd0);
                                3'd5: answer(1'b0, {13'd0, state[u]});
                                3'd6: answer(1'b0, {12'd0, bad[u], busy[u], frozen[u], dirty[u]});
                                3'd7: answer(1'b0, epoch[u]);
                            endcase
                    end else if (is_dirty) begin
                        // The host sees every write to the hard disk itself.
                        if (index >= 8'd128) answer(1'b1, E_INDEX);
                        else if (argument != 0) answer(1'b1, E_ARGUMENT);
                        else answer(!frozen[0], frozen[0] ? 16'd0 : E_STATE);
                    end else if (!exists) answer(1'b1, E_INDEX);
                    else if (is_control)
                        case (argument)
                            16'(`FES_COMPUTER_DISK_CONTROL_PREPARE), 16'(`FES_COMPUTER_DISK_CONTROL_EJECT):
                                if (!may_change || (frozen[u] && !saved[u])) answer(1'b1, E_STATE);
                                else begin
                                    state[u] <= argument == 16'(`FES_COMPUTER_DISK_CONTROL_EJECT) ? EMPTY : LOADING;
                                    bad[u] <= 1'b0;
                                    if (staged_unit == u) staged <= '0;
                                    step <= DRAIN;
                                end
                            16'(`FES_COMPUTER_DISK_CONTROL_COMMIT):
                                if (!may_change || state[u] != LOADING || have != 4'd8) answer(1'b1, E_STATE);
                                else begin
                                    state[u] <= VERIFYING; bad[u] <= 1'b0; staged <= '0;
                                    if (hard) {sectors, cylinders, heads, spt} <=
                                                  {next_sectors, next_cylinders, next_heads, next_spt};
                                    else begin
                                        crc[u[1]] <= next_crc; protect[u[1]] <= next_protect; raw[u[1]] <= next_raw;
                                    end
                                    answer(1'b0, 16'd0);
                                end
                            16'(`FES_COMPUTER_DISK_CONTROL_FREEZE):
                                if (state[u] != READY) answer(1'b1, E_STATE);
                                else begin saved[u] <= 1'b0; step <= FENCE; end
                            16'(`FES_COMPUTER_DISK_CONTROL_RESUME): begin
                                {frozen[u], saved[u]} <= '0;
                                answer(1'b0, 16'd0);
                            end
                            16'(`FES_COMPUTER_DISK_CONTROL_SAVED):
                                if (!frozen[u] || busy[u]) answer(1'b1, E_STATE);
                                else begin
                                    dirty[u] <= 1'b0; saved[u] <= 1'b1;
                                    answer(1'b0, 16'd0);
                                end
                            default: answer(1'b1, E_ARGUMENT);
                        endcase
                    else if (is_commit) begin
                        if (!may_change || state[u] != LOADING) answer(1'b1, E_STATE);
                        else if (index[2:0] != 3'd0 && {1'b0, index[2:0]} != have) answer(1'b1, E_INDEX);
                        else if (index[2:0] == 3'd0 && have != 0) answer(1'b1, E_INDEX);
                        else if (!word_ok) answer(1'b1, E_ARGUMENT);
                        else begin
                            staged_unit <= u;
                            staged <= {1'b0, index[2:0]} + 4'd1;
                            case (index[2:0])
                                3'd0: next_sectors[15:0]  <= argument;
                                3'd1: next_sectors[31:16] <= argument;
                                3'd2: next_cylinders <= argument;
                                3'd3: next_heads <= argument[4:0];
                                3'd4: next_spt <= argument[5:0];
                                3'd5: next_crc[15:0]  <= argument;
                                3'd6: next_crc[31:16] <= argument;
                                3'd7: next_protect <= argument[0];
                            endcase
                            if (index[2:0] == 3'd4) step <= SHAPE;
                            else answer(1'b0, 16'd0);
                        end
                    end else answer(1'b1, 16'(`FES_COMPUTER_ERROR_INVALID_OPCODE));
                end
                // The disk is out. What was on its way to the image still gets there.
                DRAIN: begin
                    settle <= settle + 3'(settle != '1);
                    if (settle == '1 && !busy[u]) begin
                        {dirty[u], frozen[u], saved[u]} <= '0;
                        answer(1'b0, 16'd0);
                    end
                end
                FENCE: begin
                    if (hard || (fenced[u] && !busy[u])) frozen[u] <= 1'b1;
                    if (frozen[u]) settle <= settle + 3'(settle != '1);
                    if (settle == '1 && (fenced[u] || !hard) && !busy[u]) answer(1'b0, 16'd0);
                end
                // A disk's cylinders, heads and sectors must fit into its size.
                SHAPE: begin
                    settle <= settle + 3'd1;
                    capacity <= 26'(next_cylinders * next_heads) * 26'(next_spt);
                    if (settle == 3'd2) begin
                        if ({6'd0, capacity} <= next_sectors) answer(1'b0, 16'd0);
                        else begin staged <= 4'd4; answer(1'b1, E_ARGUMENT); end
                    end
                end
                default: if (!request) step <= IDLE;
            endcase
    end
endmodule
