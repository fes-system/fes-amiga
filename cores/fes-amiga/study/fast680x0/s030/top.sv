// The A4000's 68030 card with its real SDRAM controller and chip model; the board bus only has vectors and a port.
module top(input logic clk3, cpu_clk, clk, rst, input logic load, input logic [24:0] load_a, input logic [15:0] load_d,
  output logic wr, output logic [23:0] wa, output logic [31:0] wd, output logic halted, output logic up);
  logic [2:0] phase; always_ff @(posedge clk) phase <= rst ? 0 : phase+1;
  logic ready, cleared; assign up = ready && cleared;
  logic board_as_n, board_rw, breset_n; logic [23:0] board_addr; logic [31:0] board_dout; logic [31:0] din;
  logic fast_read, fast_write, fast_hit, fast_taken; logic [25:2] fast_addr; logic [3:0] fast_be, fast_valid; logic [31:0] fast_wdata; logic [31:0] fast_line[4];
  assign breset_n = up;
  always_comb case(board_addr[3:2]) 0: din=32'h07F00000; 1: din=32'h07000000; default: din=0; endcase
  a1230_card #(.FPU(0),.A4000(1)) card(.clk,.cpu_clk,.rst,.phase0(phase[0]),.board_reset_in_n(breset_n),.board_reset_out(),.board_addr,.board_beyond(),
   .board_as_n,.board_rw,.board_fc(),.board_siz(),.board_dout,.board_din(din),.board_dsack_n(2'b00),.board_berr_n(1'b1),.board_ipl_n(3'b111),.*);
  logic as_q; always_ff @(posedge clk) begin as_q<=board_as_n; wr <= as_q && !board_as_n && !board_rw; wa<=board_addr; wd<=board_dout; end
  logic ras_n,cas_n,we_n,dq_oe; logic [1:0] cs_n,ba,dqm; logic [12:0] a; logic [15:0] dq_o,dq_i,q; 
  logic [4:0] slot_step; logic slot_first,slot_first_we,slot_second,slot_second_we,slot_command,holds_second,own_go,own_oe;
  logic [31:0] in_words; logic [2:0] own_command; logic [1:0] own_ba,own_dqm; logic [12:0] own_a; logic [15:0] own_dq;
  a1200_sdram sdram(.clk,.clk3,.rst,.phase,.ready,.ram_req(1'b0),.ram_we(1'b0),.ram_be('0),.ram_addr('0),.ram_wdata('0),.ram_rdata(),
   .cpu_req(1'b0),.cpu_we(1'b0),.cpu_be('0),.cpu_addr('0),.cpu_wdata('0),.cpu_rdata(),.cpu_ack(),.io_req(1'b0),.io_be('0),.io_addr('0),.io_wdata('0),.io_ack(),.*);
  a1230_sdram #(.CLEAR(0)) fast(.start(ready),.*);
  logic drive;
  fes_sdram_chip #(.CHIP(2),.CLK_PS(11640),.T_INIT_PS(100000000),.T_REFI_PS(7800000),.POSTPONE_MAX(1),.INIT_ORDER(0),.EXPECT_EMRS(1)) chip(.clk(!clk3),.cke(1'b1),
   .cs_n(cs_n[1]),.ras_n,.cas_n,.we_n,.ba,.a,.dqm,.dq_in(dq_o),.dq_in_oe(dq_oe),.fault(4'd0),.dq_out(q),.drive,.violations(),.refreshes(),.activates(),.columns());
  always_ff @(negedge clk3) dq_i <= q;
  always @(posedge load) chip.mem[load_a] = load_d;
endmodule
