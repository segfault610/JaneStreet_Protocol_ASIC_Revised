/*
 * Per-Block Unit Testbench: flex_timer + flex_timer_trig
 * Verifies:
 *   1. I2C Pin-Matches-Output hardware clock stretching pause & resume
 *   2. 1-rule edge-blanked clock recovery (resyncs on bit edge, ignores mid-bit trap edge)
 *   3. DUAL_PWM exact high/low pulse widths
 *   4. DEADLINE_16 sticky missed flag detection
 *   5. EXT_CLK slave mode continuous auto-reload
 */
`timescale 1ns/1ps
`default_nettype none

module tb_timer;
  logic        clk = 1'b0;
  logic        rst_n = 1'b0;
  logic        reg_we = 1'b0;
  logic [3:0]  reg_addr = 4'd0;
  logic [7:0]  reg_wdata = 8'd0;
  logic [7:0]  reg_rdata;
  logic [12:0] pin_in = 13'h1FFF;
  logic [12:0] pin_rise = 13'd0;
  logic [12:0] pin_fall = 13'd0;
  logic [3:0]  sh_buf_loaded = 4'd0;
  logic [3:0]  tm_active_all = 4'd0;
  logic        wait_clr_pulse = 1'b0;
  logic        tm_out, tm_active, tm_shift_rise, tm_shift_fall;
  logic        tm_load_pulse, tm_store_pulse, tm_flag;

  always #5 clk = ~clk;

  flex_timer #(.IDX(0)) dut (
      .clk            (clk),
      .rst_n          (rst_n),
      .soft_rst       (1'b0),
      .reg_we         (reg_we),
      .reg_addr       (reg_addr),
      .reg_wdata      (reg_wdata),
      .reg_rdata      (reg_rdata),
      .pin_in         (pin_in),
      .pin_rise       (pin_rise),
      .pin_fall       (pin_fall),
      .sh_buf_loaded  (sh_buf_loaded),
      .tm_active_all  (tm_active_all),
      .wait_clr_pulse (wait_clr_pulse),
      .tm_out         (tm_out),
      .tm_active      (tm_active),
      .tm_shift_rise  (tm_shift_rise),
      .tm_shift_fall  (tm_shift_fall),
      .tm_load_pulse  (tm_load_pulse),
      .tm_store_pulse (tm_store_pulse),
      .tm_flag        (tm_flag)
  );

  int errors = 0;

  task automatic wr(input logic [3:0] a, input logic [7:0] d);
    @(negedge clk); reg_we = 1'b1; reg_addr = a; reg_wdata = d;
    @(posedge clk); #1; reg_we = 1'b0;
  endtask

  task automatic rd(input logic [3:0] a, output logic [7:0] d);
    @(negedge clk); reg_addr = a; #1; d = reg_rdata;
  endtask

  initial begin
    int c, rises, stores, hi_cnt, lo_cnt;
    logic [7:0] st;

    repeat (3) @(posedge clk);
    rst_n = 1'b1;

    // 1. I2C Clock Stretching
    wr(4'h1, 8'h00); // PINSEL=0
    wr(4'h2, 8'd4);  // div=4
    wr(4'h3, 8'd5);  // 6 edges
    wr(4'h0, 8'h11); // DUAL_BAUD_BIT + STRETCH
    pin_in[0] = 1'b0;
    wr(4'h7, 8'h01); // SW_START
    repeat (10) @(posedge clk);
    if (!tm_out) begin $display("FAIL [stretch]: expected tm_out=1"); errors++; end
    repeat (20) @(posedge clk);
    if (!tm_out || !tm_active) begin $display("FAIL [stretch]: timer did not pause!"); errors++; end
    pin_in[0] = 1'b1;
    repeat (80) @(posedge clk);
    if (tm_active || !tm_flag) begin $display("FAIL [stretch]: timer failed to finish"); errors++; end

    // 2. 1-Rule Edge-Blanked Clock Recovery
    wr(4'h0, 8'h00);
    wr(4'h1, 8'h01); // PINSEL=1
    wr(4'h2, 8'd9);  // half-bit=10 cyc
    wr(4'h3, 8'hFF); // free-running
    wr(4'h0, 8'h21); // DUAL_BAUD_BIT + RESYNC
    wr(4'h7, 8'h01);
    repeat (4) @(posedge clk);
    @(negedge clk); pin_rise[1] = 1'b1; @(posedge clk); @(negedge clk); pin_rise[1] = 1'b0;
    rises = 0;
    for (c = 0; c < 14; c++) begin
      if (c == 4) begin @(negedge clk); pin_fall[1] = 1'b1; end
      @(posedge clk); #1;
      if (c == 4) begin @(negedge clk); pin_fall[1] = 1'b0; end
      if (tm_shift_rise) rises++;
    end
    if (rises != 1) begin $display("FAIL [resync]: expected 1 sample rise, got %0d", rises); errors++; end

    // 3. DUAL_PWM exact high/low pulse widths
    wr(4'h0, 8'h00);
    wr(4'h2, 8'd5);  // high = 6 cyc
    wr(4'h3, 8'd3);  // low  = 4 cyc
    wr(4'h0, 8'h02); // DUAL_PWM one-shot
    wr(4'h7, 8'h01);
    hi_cnt = (tm_active && tm_out) ? 1 : 0; lo_cnt = 0;
    for (c = 0; c < 14; c++) begin
      @(posedge clk); #1;
      if (tm_active) begin
        if (tm_out) hi_cnt++; else lo_cnt++;
      end
    end
    if (hi_cnt != 6 || lo_cnt != 4) begin
      $display("FAIL [pwm]: hi=%0d lo=%0d (exp 6, 4)", hi_cnt, lo_cnt); errors++;
    end

    // 4. DEADLINE_16 sticky missed flag
    wr(4'h0, 8'h00);
    wr(4'h6, 8'h09); // clear flag & missed
    wr(4'h2, 8'd4);  // period = 5 cyc
    wr(4'h3, 8'd0);
    wr(4'h0, 8'h83); // DEADLINE_16 + AUTO_REL
    wr(4'h7, 8'h01);
    repeat (15) @(posedge clk);
    rd(4'h6, st);
    if (!st[0] || !st[3]) begin $display("FAIL [deadline]: expected flag & missed, stat=0x%02h", st); errors++; end

    // 5. EXT_CLK continuous auto-reload (2 frames of 4 edges each)
    wr(4'h0, 8'h00);
    wr(4'h1, 8'h02); // PINSEL=2, TRIG_SRC=0
    wr(4'h3, 8'd3);  // 4 edges per frame
    wr(4'h0, 8'h85); // DUAL_BAUD_BIT + EXT_CLK + AUTO_REL
    wr(4'h7, 8'h01);
    stores = 0;
    for (c = 0; c < 8; c++) begin
      @(negedge clk);
      if (c[0] == 1'b0) pin_rise[2] = 1'b1; else pin_fall[2] = 1'b1;
      @(posedge clk); #1;
      pin_rise[2] = 1'b0; pin_fall[2] = 1'b0;
      if (tm_store_pulse) stores++;
    end
    if (stores != 2) begin $display("FAIL [ext_clk]: expected 2 store pulses, got %0d", stores); errors++; end

    if (errors == 0) begin
      $display("PASS: tb_timer (stretch, resync, PWM, deadline, and EXT_CLK auto-reload verified)");
      $finish;
    end else begin
      $display("FAIL: tb_timer had %0d errors", errors);
      $fatal(1);
    end
  end
endmodule

`default_nettype wire
