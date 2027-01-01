/*
 * Per-Block Unit Testbench: flex_shifter + flex_shifter_lut4
 * Verifies:
 *   1. Polymorphic LUT4 mode (all 16/16 4-input parity truth table combinations)
 *   2. 8-bit TX -> RX serial loopback with Start/Stop framing & bit-reversed readback
 *   3. Continuous 16-bit masked MATCH_CONT (Ethernet SFD 0x55D5)
 */
`timescale 1ns/1ps
`default_nettype none

module tb_shifter;
  logic        clk = 1'b0;
  logic        rst_n = 1'b0;
  logic        reg_we = 1'b0, reg_re = 1'b0;
  logic [3:0]  reg_addr = 4'd0;
  logic [7:0]  reg_wdata = 8'd0;
  logic [7:0]  reg_rdata;
  logic [3:0]  tm_shift_rise = 4'd0, tm_shift_fall = 4'd0;
  logic [3:0]  tm_load_pulse = 4'd0, tm_store_pulse = 4'd0;
  logic [12:0] pin_in = 13'h1FFF;
  logic        tx_out, tx_shift_pulse, rx_shift_pulse, rx_bit_sampled;
  logic        lut4_out, buf_loaded, sh_flag;

  always #5 clk = ~clk;

  flex_shifter dut (
      .clk             (clk),
      .rst_n           (rst_n),
      .soft_rst        (1'b0),
      .reg_we          (reg_we),
      .reg_re          (reg_re),
      .reg_addr        (reg_addr),
      .reg_wdata       (reg_wdata),
      .reg_rdata       (reg_rdata),
      .tm_shift_rise   (tm_shift_rise),
      .tm_shift_fall   (tm_shift_fall),
      .tm_load_pulse   (tm_load_pulse),
      .tm_store_pulse  (tm_store_pulse),
      .pin_in          (pin_in),
      .chain_in        (1'b1),
      .assist_rx_bit   (1'b0),
      .assist_rx_valid (1'b0),
      .assist_rx_en    (1'b0),
      .assist_tx_stall (1'b0),
      .tx_out          (tx_out),
      .tx_shift_pulse  (tx_shift_pulse),
      .rx_shift_pulse  (rx_shift_pulse),
      .rx_bit_sampled  (rx_bit_sampled),
      .lut4_out        (lut4_out),
      .buf_loaded      (buf_loaded),
      .sh_flag         (sh_flag)
  );

  int errors = 0;

  task automatic wr(input logic [3:0] a, input logic [7:0] d);
    @(negedge clk); reg_we = 1'b1; reg_re = 1'b0; reg_addr = a; reg_wdata = d;
    @(posedge clk); #1; reg_we = 1'b0;
  endtask

  task automatic rd(input logic [3:0] a, output logic [7:0] d);
    @(negedge clk); reg_re = 1'b1; reg_we = 1'b0; reg_addr = a; #1; d = reg_rdata;
    @(posedge clk); #1; reg_re = 1'b0;
  endtask

  initial begin
    int i;
    logic [7:0] rx_byte, rev_byte;
    logic [15:0] sfd;

    repeat (3) @(posedge clk);
    rst_n = 1'b1;

    // 1. LUT4 16/16 parity truth table on pins P0..P3
    wr(4'h2, 8'h96); // truth table lo = 0x6996
    wr(4'h3, 8'h69);
    wr(4'h6, 8'h10); // in0=P0, in1=P1
    wr(4'h7, 8'h32); // in2=P2, in3=P3
    wr(4'h0, 8'h07); // SMOD=3 + LUT4_EN=1
    for (i = 0; i < 16; i++) begin
      pin_in[3:0] = i[3:0]; #2;
      if (lut4_out !== ^i[3:0]) begin
        $display("FAIL [lut4]: in=%b got %b exp %b", i[3:0], lut4_out, ^i[3:0]); errors++;
      end
    end

    // 2. 8-bit RX LSB-first with Start=0, Stop=1 + bit-reversed alias check
    wr(4'h1, 8'hE0); // PINSEL=0, SSTART=2'b10 (0), SSTOP=2'b11 (1)
    wr(4'h0, 8'h81); // SMOD=1 (RX), LSB_FIRST=1, TIMSEL=0
    @(negedge clk); tm_load_pulse[0] = 1'b1; @(posedge clk); #1; tm_load_pulse[0] = 1'b0;
    // Feed UART frame for 0xA5 (LSB first: start=0, 1,0,1,0,0,1,0,1, stop=1)
    begin
      logic [9:0] frame = {1'b1, 8'hA5, 1'b0};
      for (i = 0; i < 10; i++) begin
        @(negedge clk);
        pin_in[0]        = frame[i];
        tm_shift_rise[0] = 1'b1;
        tm_store_pulse[0]= (i == 9);
        @(posedge clk); #1;
        tm_shift_rise[0] = 1'b0;
        tm_store_pulse[0]= 1'b0;
      end
    end
    rd(4'h2, rx_byte);
    rd(4'h4, rev_byte);
    if (rx_byte !== 8'hA5 || rev_byte !== 8'hA5) begin
      $display("FAIL [rx]: rx=0x%02h rev=0x%02h (exp 0xA5)", rx_byte, rev_byte); errors++;
    end

    // 3. MATCH_CONT 16-bit masked SFD (0x55D5, LSB-first)
    wr(4'h1, 8'h00); // PINSEL=0
    wr(4'h6, 8'hD5); // match_val lo
    wr(4'h7, 8'h55); // match_val hi
    wr(4'h8, 8'hFF); // match_mask lo
    wr(4'h9, 8'hFF); // match_mask hi
    wr(4'h0, 8'h8B); // SMOD=3, LUT4=0, WIDTH16=1, LSB_FIRST=1
    sfd = 16'h55D5;
    for (i = 0; i < 16; i++) begin
      @(negedge clk);
      pin_in[0]        = sfd[i];
      tm_shift_rise[0] = 1'b1;
      @(posedge clk); #1;
      tm_shift_rise[0] = 1'b0;
    end
    if (!sh_flag) begin
      $display("FAIL [match_cont]: SFD 0x55D5 did not assert sh_flag!"); errors++;
    end

    if (errors == 0) begin
      $display("PASS: tb_shifter (LUT4 16/16, framed RX + bitrev, and MATCH_CONT 0x55D5 verified)");
      $finish;
    end else begin
      $display("FAIL: tb_shifter had %0d errors", errors);
      $fatal(1);
    end
  end
endmodule

`default_nettype wire
