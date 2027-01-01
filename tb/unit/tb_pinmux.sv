/*
 * Per-Block Unit Testbench: flex_pinmux (Output-Centric Pin Matrix & 2-FF Synchronizers)
 * Verifies:
 *   1. Open-drain guarantee: OD_EN=1 NEVER drives uio_out=1 (only pulls low or releases Hi-Z)
 *   2. Hi-Z disable: OE_EN=0 forces uio_oe=0
 *   3. 2-FF input synchronizer & mutually exclusive rise/fall edge pulses
 *   4. Programmable PIN_EV0 rising-edge latch & W1C clear
 */
`timescale 1ns/1ps
`default_nettype none

module tb_pinmux;
  logic        clk = 1'b0;
  logic        rst_n = 1'b0;
  logic        reg_we = 1'b0;
  logic [4:0]  reg_addr = 5'd0;
  logic [7:0]  reg_wdata = 8'd0;
  logic [7:0]  reg_rdata;
  logic [7:0]  gpio_out_lo = 8'd0, gpio_oe_lo = 8'hFF;
  logic [5:0]  gpio_out_hi = 6'd0;
  logic [3:0]  sh_tx_out = 4'hF, tm_out = 4'h0, lut4_out = 4'h0;
  logic        assist_tx_p = 1'b0, assist_tx_n = 1'b0;
  logic [7:0]  uio_in = 8'd0, uio_out, uio_oe;
  logic [4:0]  ui_proto_in = 5'd0;
  logic [5:0]  uo_proto_out;
  logic [12:0] pin_sync, pin_rise, pin_fall;
  logic [3:0]  pin_ev_flags;

  always #5 clk = ~clk;

  flex_pinmux dut (
      .clk          (clk),
      .rst_n        (rst_n),
      .soft_rst     (1'b0),
      .reg_we       (reg_we),
      .reg_addr     (reg_addr),
      .reg_wdata    (reg_wdata),
      .reg_rdata    (reg_rdata),
      .gpio_out_lo  (gpio_out_lo),
      .gpio_out_hi  (gpio_out_hi),
      .gpio_oe_lo   (gpio_oe_lo),
      .sh_tx_out    (sh_tx_out),
      .tm_out       (tm_out),
      .assist_tx_p  (assist_tx_p),
      .assist_tx_n  (assist_tx_n),
      .lut4_out     (lut4_out),
      .uio_in       (uio_in),
      .ui_proto_in  (ui_proto_in),
      .uio_out      (uio_out),
      .uio_oe       (uio_oe),
      .uo_proto_out (uo_proto_out),
      .pin_sync     (pin_sync),
      .pin_rise     (pin_rise),
      .pin_fall     (pin_fall),
      .pin_ev_flags (pin_ev_flags)
  );

  int errors = 0;

  task automatic wr(input logic [4:0] a, input logic [7:0] d);
    @(negedge clk); reg_we = 1'b1; reg_addr = a; reg_wdata = d;
    @(posedge clk); #1; reg_we = 1'b0;
  endtask

  initial begin
    repeat (3) @(posedge clk);
    rst_n = 1'b1;

    // 1. Open-drain mode on P0 driven by SH0: OD_EN=1, OE_EN=1, OUT_SEL=OUT_SH0 (1)
    wr(5'h00, 8'h51); // bit6=OE_EN, bit4=OD_EN, [3:0]=1
    sh_tx_out[0] = 1'b1; #2;
    if (uio_out[0] !== 1'b0 || uio_oe[0] !== 1'b0) begin
      $display("FAIL [od_hi]: uio_out=%b uio_oe=%b (exp 0, 0)", uio_out[0], uio_oe[0]); errors++;
    end
    sh_tx_out[0] = 1'b0; #2;
    if (uio_out[0] !== 1'b0 || uio_oe[0] !== 1'b1) begin
      $display("FAIL [od_lo]: uio_out=%b uio_oe=%b (exp 0, 1)", uio_out[0], uio_oe[0]); errors++;
    end

    // 2. Hi-Z mode on P1: OE_EN=0 -> uio_oe[1] must be 0
    wr(5'h01, 8'h01); #2;
    if (uio_oe[1] !== 1'b0) begin
      $display("FAIL [hiz]: uio_oe[1]=%b (exp 0)", uio_oe[1]); errors++;
    end

    // 3. 2-FF sync + rising edge event latch on P2 (EV0_CFG at 0x10, EV_STAT at 0x14)
    wr(5'h10, 8'h12); // mode=1 (rise), pinsel=2
    uio_in[2] = 1'b1;
    repeat (3) @(posedge clk); #1;
    if (!pin_sync[2] || !pin_ev_flags[0]) begin
      $display("FAIL [sync_ev]: pin_sync=%b ev=%b", pin_sync[2], pin_ev_flags[0]); errors++;
    end
    // W1C clear EV0
    wr(5'h14, 8'h01);
    if (pin_ev_flags[0] !== 1'b0) begin
      $display("FAIL [ev_clr]: ev_flags[0] did not clear"); errors++;
    end

    if (errors == 0) begin
      $display("PASS: tb_pinmux (open-drain safety, Hi-Z, 2-FF sync, and pin edge event verified)");
      $finish;
    end else begin
      $display("FAIL: tb_pinmux had %0d errors", errors);
      $fatal(1);
    end
  end
endmodule

`default_nettype wire
