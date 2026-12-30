// SPDX-License-Identifier: GPL-3.0-or-later
// The AmigaNext's choice between the Amiga's picture and the graphics board's, between fes_de25_raw_capture_dyn and
// the window. The host takes the frame with the newest sequence number of three slots, whatever its kind.
//
// The Amiga's frames are copies in the slots, and pass through here. The board's picture stays in its memory, and
// its frame is a trailer that says where ("FVD1", FES's docs/design/cpu-hdmi-capture-path.md). It gets one at HDMI's
// vertical sync, if the picture may have changed since the last. While the board shows, the
// Amiga's frames end here. The change goes from whole frame to whole frame, and the numbers go on.
module amiga_screen (
    input  logic         clk, reset,
    input  logic         show,
    input  logic [26:0]  start,
    input  logic [15:0]  stride,
    input  logic         changed,
    output logic         seen,
    input  logic         vsync,           // one clock
    input  logic [63:0]  clocks,
    input  logic [27:0]  s_address,
    input  logic [7:0]   s_burstcount,
    input  logic         s_write,
    input  logic [127:0] s_writedata,
    input  logic [15:0]  s_byteenable,
    output logic         s_waitrequest,
    output logic [27:0]  m_address,
    output logic [7:0]   m_burstcount,
    output logic         m_write,
    output logic [127:0] m_writedata,
    output logic [15:0]  m_byteenable,
    input  logic         m_waitrequest
);
    localparam logic [31:0] MAGIC = 32'h3144_5646;                       // FVD1
    localparam logic [31:0] MEMORY = 32'h0810_0000;                      // the board's memory in the window
    logic        amiga;                   // its frames pass
    logic        fresh;                   // the board has the screen, and no frame there yet
    logic [31:0] newest, ahead;           // the last number; how far the capture's own are behind
    logic [2:0]  slot;                    // address bits 19 to 17: 5, 6 and 7
    logic [2:0]  step;                    // of a trailer: 0 for none, then five writes
    logic [26:0] at;
    logic [15:0] pitch;
    logic [63:0] stamp;

    wire trailer = s_address[27:20] == 8'd0 && &s_address[16:2];
    wire commit  = trailer && s_address[1:0] == 2'd0 && s_writedata[31:0] != 0;
    wire beacon  = trailer && s_address[1:0] == 2'd2 && s_byteenable == 16'h00FF;     // the host needs it in any case
    wire pass    = amiga || beacon;
    assign s_waitrequest = step != 0 || (pass && m_waitrequest);
    logic [127:0] renumbered;
    always_comb begin
        renumbered = s_writedata;
        if (trailer && s_address[1:0] == 2'd0 && s_writedata[31:0] != 0) renumbered[31:0] = s_writedata[31:0] + ahead;
        if (trailer && ^s_address[1:0] && s_writedata[95:64] != 0) renumbered[95:64] = s_writedata[95:64] + ahead;
    end
    always_comb begin
        m_address = s_address; m_burstcount = s_burstcount; m_write = s_write && pass;
        m_writedata = renumbered; m_byteenable = s_byteenable;
        if (step != 0) begin
            m_burstcount = 8'd1; m_write = 1'b1; m_byteenable = '1;
            m_address = {8'd0, slot, 15'h7FFF, 2'd0};
            case (step)
                3'd1: m_writedata = '0;                                   // no frame here while it changes
                3'd2: begin m_address[1:0] = 2'd1; m_writedata = {96'd0, MAGIC}; end
                3'd3: begin m_address[1:0] = 2'd2; m_writedata = '0; m_byteenable = 16'hFF00; end
                3'd4: begin m_address[1:0] = 2'd3; m_writedata = {32'd0, 16'd720, 16'd1280, 16'd0, pitch, MEMORY + 32'(at)}; end
                default: m_writedata = {stamp, 32'd0, newest};
            endcase
        end
    end
    logic        due;                     // the sync has come, and the master was not free yet
    wire take = step == 0 && !amiga && show && (vsync || due) && (changed || fresh) && !m_write;
    assign seen = take;
    always_ff @(posedge clk)
        if (reset) begin
            amiga <= 1'b1; {fresh, newest, ahead, step, due} <= '0; slot <= 3'd5;
        end else begin
            if (step == 0 && s_write && !s_waitrequest && commit) begin
                amiga <= !show; fresh <= show && amiga;
                if (amiga) begin newest <= renumbered[31:0]; slot <= s_address[19:17] == 3'd7 ? 3'd5 : s_address[19:17] + 3'd1; end
                else ahead <= newest - s_writedata[31:0];
            end
            due <= (vsync || due) && m_write && !amiga;
            if (take) begin step <= 3'd1; fresh <= 1'b0; newest <= newest + 32'd1; at <= start; pitch <= stride; stamp <= clocks; end
            if (step != 0 && !m_waitrequest) begin
                step <= step == 3'd5 ? 3'd0 : step + 3'd1;
                if (step == 3'd5) slot <= slot == 3'd7 ? 3'd5 : slot + 3'd1;
            end
        end
endmodule
