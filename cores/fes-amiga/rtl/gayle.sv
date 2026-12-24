// SPDX-License-Identifier: GPL-3.0-or-later
// Gayle's registers: the interrupt of the IDE port, the ID, and the PCMCIA slot's
// control with no card in it. gary.sv does her address decoding.
//
//   DA8000  status      7 IDE interrupt line, 6 card detect, 5 BVD1, 4 BVD2, 3 write
//                       protect, 2 busy/interrupt, 1 card audio, 0 card disable
//   DA9000  change      7 to 2 remember an event of the line above until a 0 is
//                       written; 1 and 0 reset the machine or end cycles with a bus
//                       error when a card goes
//   DAA000  interrupts  7 to 2 enable the events above; 1 and 0 raise the battery's
//                       and the busy line's from INT2 to INT6
//   DAB000  card        speed and programming voltage
//   DE1000  ID          one bit per read in bit 7, the highest first; a write starts again
//
// The registers are on the upper half of the data bus: bit 7 here is D15.
//
// Kickstart 2.05 and 3.1 are the evidence for the IDE's bits and the ID. Their
// interrupt server reads the drive's status, which ends its request, and then
// clears bit 7 of DA9000, so that bit is a memory and not the line. They compare
// four bits of the ID with 1101. The four below are a guess for the A600 (0000).
module gayle
#(
    parameter logic [7:0] ID = 8'hD0
) (
    input  logic        clk, rst,
    // One access: a select with rd or wr for the length of the data strobe.
    input  logic        sel_reg, sel_id,  // DA8000-DAFFFF, DE1000-DE1FFF
    input  logic [13:12] addr,
    input  logic        rd, wr,
    input  logic [7:0]  wdata,
    output logic [7:0]  rdata,
    input  logic        ide_irq,
    output logic        int2_n
);
    logic       ide_q, ide_event, wr_q, id_rd_q;
    logic [1:0] status, change;
    logic [7:0] enable, card, id;

    always_comb begin
        rdata = 8'h00;
        if (sel_id) rdata = {id[7], 7'h00};
        else case (addr)
            2'd0: rdata = {ide_irq, 5'b0, status};
            2'd1: rdata = {ide_event, 5'b0, change};
            2'd2: rdata = enable;
            2'd3: rdata = card;
        endcase
    end

    always_ff @(posedge clk) begin
        ide_q   <= ide_irq;
        wr_q    <= wr;
        id_rd_q <= sel_id && rd;
        if (wr && !wr_q && sel_reg)
            case (addr)
                2'd0: status <= wdata[1:0];
                2'd1: begin change <= wdata[1:0]; ide_event <= ide_event && wdata[7]; end
                2'd2: enable <= wdata;
                2'd3: card   <= wdata;
            endcase
        if (ide_irq && !ide_q) ide_event <= 1'b1;
        if (sel_id && wr) id <= ID;
        else if (id_rd_q && !(sel_id && rd)) id <= {id[6:0], 1'b1};    // after the read
        if (rst) begin
            {ide_q, ide_event, wr_q, id_rd_q} <= '0;
            {status, change, enable, card} <= '0;
            id <= ID;
        end
    end
    assign int2_n = !(ide_event && enable[7]);
endmodule
