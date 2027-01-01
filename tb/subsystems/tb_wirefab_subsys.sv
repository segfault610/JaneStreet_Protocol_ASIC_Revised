/*
 * Subsystem Integration Testbench 1: flex_wirefab_subsys
 * Tests Plane 2 (4x Shifters + 4x Timers + Bit-Assist + Pin Matrix) together:
 *   1. Autonomous LUT4 4-input parity routed through PinMux (P8..P11 -> P13)
 *   2. End-to-end 3 Mbaud UART TX (SH0/TM0 -> P0) looped into RX (P1 -> SH1/TM1)
 */
`timescale 1ns/1ps
`default_nettype none

module tb_wirefab_subsys;
  logic        clk = 1'b0;
  logic        rst_n = 1'b0;
  logic        io_re = 1'b0, io_we = 1'b0;
  logic [7:0]  io_addr = 8'd0, io_wdata = 8'd0, io_rdata;
  logic [7:0]  uio_in, uio_out, uio_oe;
  logic [4:0]  ui_proto_in = 5'd0;
  logic [5:0]  uo_proto_out;
  logic [12:0] pin_sync;
  logic [3:0]  pin_ev_flags, sh_flag, tm_flag;
  logic        assist_ev;

  always #5 clk = ~clk;

  // External loopback wire: P0 (UART TX) -> P1 (UART RX)
  assign uio_in[0]   = uio_oe[0] ? uio_out[0] : 1'b1;
  assign uio_in[1]   = uio_in[0];
  assign uio_in[7:2] = 6'h3F;

  flex_wirefab_subsys dut (
      .clk          (clk),
      .rst_n        (rst_n),
      .soft_rst     (1'b0),
      .io_re        (io_re),
      .io_we        (io_we),
      .io_addr      (io_addr),
      .io_wdata     (io_wdata),
      .io_rdata     (io_rdata),
      .gpio_out_lo  (8'd0),
      .gpio_out_hi  (6'd0),
      .gpio_oe_lo   (8'd0),
      .tm_clr_pulse (4'd0),
      .uio_in       (uio_in),
      .ui_proto_in  (ui_proto_in),
      .uio_out      (uio_out),
      .uio_oe       (uio_oe),
      .uo_proto_out (uo_proto_out),
      .pin_sync     (pin_sync),
      .pin_ev_flags (pin_ev_flags),
      .sh_flag      (sh_flag),
      .tm_flag      (tm_flag),
      .assist_ev    (assist_ev)
  );

  int errors = 0;

  task automatic io_wr(input logic [7:0] a, input logic [7:0] d);
    @(negedge clk); io_we = 1'b1; io_re = 1'b0; io_addr = a; io_wdata = d;
    @(posedge clk); #1; io_we = 1'b0;
  endtask

  task automatic io_rd(input logic [7:0] a, output logic [7:0] d);
    @(negedge clk); io_re = 1'b1; io_we = 1'b0; io_addr = a; #1; d = io_rdata;
    @(posedge clk); #1; io_re = 1'b0;
  endtask

  initial begin
    int i, t;
    logic [7:0] rx_b;

    repeat (4) @(posedge clk);
    rst_n = 1'b1;

    // 1. Configure SH3 as LUT4 parity on P8..P11 -> P13 (uo_proto_out[0])
    io_wr(8'h52, 8'h96); // SH3_DATA_LO
    io_wr(8'h53, 8'h69); // SH3_DATA_HI
    io_wr(8'h56, 8'h98); // in0=P8, in1=P9
    io_wr(8'h57, 8'hBA); // in2=P10, in3=P11
    io_wr(8'h50, 8'h07); // SH3_CTL: LUT4
    io_wr(8'hE8, 8'h4E); // P13_CFG: OE=1, OUT_LUT3 (0x0E)
    for (i = 0; i < 16; i++) begin
      ui_proto_in[3:0] = i[3:0];
      repeat (3) @(posedge clk); #1;
      if (uo_proto_out[0] !== ^i[3:0]) begin
        $display("FAIL [wirefab_lut4]: in=%b got %b exp %b", i[3:0], uo_proto_out[0], ^i[3:0]); errors++;
      end
    end

    // 2. Configure 3 Mbaud UART TX (SH0+TM0 -> P0) and RX (P1 -> SH1+TM1)
    io_wr(8'hE0, 8'h41); // P0_CFG: OE=1, OUT_SH0
    io_wr(8'h21, 8'hE0); // SH0_CFG: SSTART=0, SSTOP=1
    io_wr(8'h20, 8'hC2); // SH0_CTL: TX, LSB_FIRST, TIMSEL=0, TIMPOL=1 (fall)
    io_wr(8'h61, 8'h40); // TM0_CFG: TRIG=SH_BUF
    io_wr(8'h62, 8'h09); // TM0_CMP_LO: div=9 (20 cyc/bit = 3 Mbaud @ 60 MHz)
    io_wr(8'h63, 8'h13); // TM0_CMP_HI: 20 edges (10 bits)
    io_wr(8'h68, 8'h00); // TM0_TRIG: trig_sh=0
    io_wr(8'h60, 8'h81); // TM0_CTL: DUAL_BAUD_BIT + AUTO_REL

    io_wr(8'h31, 8'hE1); // SH1_CFG: PINSEL=1 (P1), SSTART=0, SSTOP=1
    io_wr(8'h30, 8'h91); // SH1_CTL: RX, LSB_FIRST, TIMSEL=1, TIMPOL=0 (rise)
    io_wr(8'h71, 8'h91); // TM1_CFG: PINSEL=1, EDGE=fall, TRIG=PIN_EDGE
    io_wr(8'h72, 8'h09); // TM1_CMP_LO: div=9
    io_wr(8'h73, 8'h12); // TM1_CMP_HI: 19 edges
    io_wr(8'h70, 8'h01); // TM1_CTL: DUAL_BAUD_BIT

    // Send 0x5C through WireFabric without any CPU!
    io_wr(8'h22, 8'h5C);
    for (t = 0; t < 400 && !sh_flag[1]; t++) @(posedge clk);
    if (!sh_flag[1]) begin
      $display("FAIL [wirefab_uart]: RX timeout waiting for sh_flag[1]"); errors++;
    end else begin
      io_rd(8'h32, rx_b);
      if (rx_b !== 8'h5C) begin
        $display("FAIL [wirefab_uart]: got 0x%02h exp 0x5C", rx_b); errors++;
      end
    end

    if (errors == 0) begin
      $display("PASS: tb_wirefab_subsys (LUT4 via PinMux + autonomous 3 Mbaud UART loopback verified)");
      $finish;
    end else begin
      $display("FAIL: tb_wirefab_subsys had %0d errors", errors);
      $fatal(1);
    end
  end
endmodule

`default_nettype wire
