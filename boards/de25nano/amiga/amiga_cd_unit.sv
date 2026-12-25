// SPDX-License-Identifier: GPL-3.0-or-later
`include "fes_computer.vh"
// The host's Disk operations for the CD32, whose only unit is 3, the CD drive of
// fes.media.atapi-cd. The host keeps the disc and serves it itself, so all that the unit
// does is to know whether there is one.
module amiga_cd_unit (
    input  logic        clk, rst,
    // From the mailbox: held until the answer, which lasts one clock.
    input  logic        request,
    input  logic [6:0]  opcode,
    input  logic [7:0]  index,
    input  logic [15:0] argument,
    output logic        response_valid, response_error,
    output logic [15:0] response_data,
    // amiga_cd_link. The host takes a disc away only when nobody reads it any more.
    output logic        ready,
    input  logic        busy
);
    localparam logic [15:0] E_INDEX    = 16'(`FES_COMPUTER_ERROR_INVALID_INDEX),
                            E_ARGUMENT = 16'(`FES_COMPUTER_ERROR_INVALID_ARGUMENT),
                            E_STATE    = 16'(`FES_COMPUTER_ERROR_INVALID_STATE);
    typedef enum logic [1:0] {
        EMPTY   = 2'(`FES_COMPUTER_MEDIA_STATE_EMPTY),
        LOADING = 2'(`FES_COMPUTER_MEDIA_STATE_LOADING),
        LOADED  = 2'(`FES_COMPUTER_MEDIA_STATE_READY)
    } state_t;
    state_t      state;
    logic [15:0] epoch;
    logic        answered, drain;
    wire         is_info    = opcode == 7'(`FES_COMPUTER_OPCODE_DISK_INFO);
    wire         is_control = opcode == 7'(`FES_COMPUTER_OPCODE_DISK_CONTROL);
    wire  [7:0]  which      = is_control ? index : {3'd0, index[7:3]};
    assign ready = state == LOADED;

    task automatic answer(input logic wrong, input logic [15:0] value);
        response_valid <= 1'b1; response_error <= wrong; response_data <= value; answered <= 1'b1;
    endtask
    always_ff @(posedge clk) begin
        response_valid <= 1'b0;
        if (rst) begin
            state <= EMPTY; epoch <= '0; {response_error, response_data, answered, drain} <= '0;
        end else if (!request) {answered, drain} <= '0;
        else if (drain) begin
            if (!busy && !answered) answer(1'b0, 16'd0);
        end else if (!answered) begin
            if (which != 8'(`FES_COMPUTER_ATAPI_CD_UNIT)) answer(1'b1, E_INDEX);
            else if (is_info) begin
                if (argument != 0) answer(1'b1, E_ARGUMENT);
                else
                    case (index[2:0])
                        3'd0: answer(1'b0, 16'(`FES_COMPUTER_ATAPI_CD_MIN_BYTES));
                        3'd1: answer(1'b0, 16'(`FES_COMPUTER_ATAPI_CD_MIN_BYTES >> 16));
                        3'd2: answer(1'b0, 16'(`FES_COMPUTER_ATAPI_CD_MAX_BYTES));
                        3'd3: answer(1'b0, 16'(`FES_COMPUTER_ATAPI_CD_MAX_BYTES >> 16));
                        3'd5: answer(1'b0, {14'd0, state});
                        3'd7: answer(1'b0, epoch);
                        default: answer(1'b0, 16'd0);
                    endcase
            end else if (is_control && argument > 16'(`FES_COMPUTER_DISK_CONTROL_SAVED)) answer(1'b1, E_ARGUMENT);
            else if (is_control && argument == 16'(`FES_COMPUTER_DISK_CONTROL_PREPARE)) begin
                state <= LOADING; drain <= 1'b1;
            end else if (is_control && argument == 16'(`FES_COMPUTER_DISK_CONTROL_EJECT)) begin
                if (state == LOADED) epoch <= epoch + 16'd1;
                state <= EMPTY; drain <= 1'b1;
            end else if (is_control && argument == 16'(`FES_COMPUTER_DISK_CONTROL_COMMIT) && state == LOADING) begin
                state <= LOADED; epoch <= epoch + 16'd1; answer(1'b0, 16'd0);
            end else answer(1'b1, E_STATE);
        end
    end
endmodule
