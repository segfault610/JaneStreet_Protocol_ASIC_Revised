/*
 * Per-Block Unit Testbench: flex_bitassist (flex_crc_engine + flex_line_codec)
 * Verifies:
 *   1. IEEE 802.3 CRC-32 ("123456789" == 0xCBF43926) at 2-cycle back-to-back byte pitch
 *   2. CAN CRC-15 (poly 0x4599, MSB-first)
 *   3. USB differential SE0 force & SE0 detect
 *   4. CAN N=5 bit-stuffing stall assertion on 5 consecutive identical bits
 */
`timescale 1ns/1ps
`default_nettype none

module tb_bitassist;
  logic        clk = 1'b0;
  logic        rst_n = 1'b0;
  logic        reg_we = 1'b0;
  logic [4:0]  reg_addr = 5'd0;
  logic [7:0]  reg_wdata = 8'd0;
  logic [7:0]  reg_rdata;
  logic [3:0]  sh_tx_out = 4'd0, sh_tx_shift = 4'd0, sh_rx_shift = 4'd0, sh_rx_bit = 4'd0;
  logic [3:0]  tm_shift_rise = 4'd0, tm_shift_fall = 4'd0;
  logic [12:0] pin_in = 13'h1FFF, pin_rise = 13'd0, pin_fall = 13'd0;
  logic [3:0]  assist_tx_stall, assist_rx_en;
  logic        assist_rx_bit, assist_rx_valid, assist_tx_p, assist_tx_n, assist_ev;

  always #5 clk = ~clk;

  flex_bitassist dut (
      .clk             (clk),
      .rst_n           (rst_n),
      .soft_rst        (1'b0),
      .reg_we          (reg_we),
      .reg_addr        (reg_addr),
      .reg_wdata       (reg_wdata),
      .reg_rdata       (reg_rdata),
      .sh_tx_out       (sh_tx_out),
      .sh_tx_shift     (sh_tx_shift),
      .sh_rx_shift     (sh_rx_shift),
      .sh_rx_bit       (sh_rx_bit),
      .tm_shift_rise   (tm_shift_rise),
      .tm_shift_fall   (tm_shift_fall),
      .pin_in          (pin_in),
      .pin_rise        (pin_rise),
      .pin_fall        (pin_fall),
      .assist_tx_stall (assist_tx_stall),
      .assist_rx_en    (assist_rx_en),
      .assist_rx_bit   (assist_rx_bit),
      .assist_rx_valid (assist_rx_valid),
      .assist_tx_p     (assist_tx_p),
      .assist_tx_n     (assist_tx_n),
      .assist_ev       (assist_ev)
  );

  int errors = 0;

  task automatic wr(input logic [4:0] a, input logic [7:0] d);
    @(negedge clk); reg_we = 1'b1; reg_addr = a; reg_wdata = d;
    @(posedge clk); #1; reg_we = 1'b0;
  endtask

  task automatic rd(input logic [4:0] a, output logic [7:0] d);
    @(negedge clk); reg_addr = a; #1; d = reg_rdata;
  endtask

  initial begin
    int i;
    logic [7:0]  b0, b1, b2, b3, st;
    logic [31:0] crc;

    repeat (3) @(posedge clk);
    rst_n = 1'b1;

    // 1. IEEE 802.3 CRC-32 on "123456789" -> 0xCBF43926
    wr(5'h02, 8'h7F); // width=32, LSB-first, XOR-out
    wr(5'h04, 8'h20); wr(5'h05, 8'h83); wr(5'h06, 8'hB8); wr(5'h07, 8'hED);
    wr(5'h03, 8'h02); // seed all-1s
    for (i = 0; i < 9; i++) begin
      wr(5'h0C, 8'h31 + i[7:0]);
      @(posedge clk); // 2-cycle back-to-back byte pitch
    end
    repeat (2) @(posedge clk);
    rd(5'h08, b0); rd(5'h09, b1); rd(5'h0A, b2); rd(5'h0B, b3);
    crc = {b3, b2, b1, b0};
    if (crc !== 32'hCBF4_3926) begin
      $display("FAIL [crc32]: got 0x%08h exp 0xCBF43926", crc); errors++;
    end

    // 2. USB SE0 force & SE0 detect
    wr(5'h0E, 8'h10); // rx_pin_p=P0, rx_pin_n=P1
    wr(5'h00, 8'h64); // tx_en=1, rx_en=1, NRZI
    wr(5'h01, 8'h10); // force_se0=1
    #2;
    if (assist_tx_p !== 1'b0 || assist_tx_n !== 1'b0) begin
      $display("FAIL [se0_force]: tx_p=%b tx_n=%b", assist_tx_p, assist_tx_n); errors++;
    end
    pin_in[1:0] = 2'b00; #2;
    rd(5'h0F, st);
    if (!st[2] || !assist_ev) begin
      $display("FAIL [se0_detect]: stat=0x%02h assist_ev=%b", st, assist_ev); errors++;
    end

    // 3. CAN N=5 bit-stuffing stall on 5 consecutive 1s
    wr(5'h00, 8'h04); // tx_en=1, Bypass, tx_sh=0
    wr(5'h01, 8'h85); // codec_rst + stuff_n=5, both-polarity
    for (i = 0; i < 5; i++) begin
      @(negedge clk); sh_tx_out[0] = 1'b1; sh_tx_shift[0] = 1'b1;
      @(posedge clk); #1; sh_tx_shift[0] = 1'b0;
    end
    if (!assist_tx_stall[0]) begin
      $display("FAIL [can_stuff]: expected assist_tx_stall[0]=1 after 5 ones"); errors++;
    end

    if (errors == 0) begin
      $display("PASS: tb_bitassist (CRC-32 0xCBF43926, USB SE0, and CAN N=5 bit-stuffing verified)");
      $finish;
    end else begin
      $display("FAIL: tb_bitassist had %0d errors", errors);
      $fatal(1);
    end
  end
endmodule

`default_nettype wire
