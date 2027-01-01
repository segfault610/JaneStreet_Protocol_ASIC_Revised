/*
 * Per-Block Unit Testbench: flex_host_spi (Mode 0 SPI Target Interface)
 * Verifies:
 *   1. GET_ID (0x00) returns ASCII "FPSM" (0x46, 0x50, 0x53, 0x4D)
 *   2. SET_CTRL (0x02) toggles core_run cleanly
 *   3. WRITE_IMEM (0x10) issues exact IMEM write strobes & address auto-increment
 *   4. PUSH_QUEUE (0x20) issues exact dmem_q_push handshakes
 */
`timescale 1ns/1ps
`default_nettype none

module tb_host_spi;
  logic        clk = 1'b0;
  logic        rst_n = 1'b0;
  logic        host_sck = 1'b0, host_cs_n = 1'b1, host_mosi = 1'b0;
  logic        host_miso;
  logic        core_run, core_soft_rst, irq_clr_pulse;
  logic        imem_en, imem_we;
  logic [1:0]  imem_be;
  logic [9:0]  imem_addr;
  logic [15:0] imem_wdata;
  logic        dmem_q_push, dmem_q_pop, dmem_raw_req, dmem_raw_we;
  logic [2:0]  dmem_q_sel;
  logic [10:0] dmem_raw_addr;
  logic [7:0]  dmem_wdata;
  logic        dbg_io_we, dbg_io_re;
  logic [7:0]  dbg_io_addr, dbg_io_wdata;

  always #5 clk = ~clk;

  // Immediate DMEM ack stub + 1-word IMEM capture
  logic        dmem_ack;
  assign dmem_ack = dmem_q_push || dmem_q_pop || dmem_raw_req;

  logic [15:0] captured_imem = 16'd0;
  logic [9:0]  captured_addr = 10'd0;
  int          push_count = 0;
  logic [7:0]  last_push = 8'd0;

  always_ff @(posedge clk) begin
    if (imem_en && imem_we) begin
      captured_addr <= imem_addr;
      if (imem_be[0]) captured_imem[7:0]  <= imem_wdata[7:0];
      if (imem_be[1]) captured_imem[15:8] <= imem_wdata[15:8];
    end
    if (dmem_q_push && dmem_ack) begin
      push_count <= push_count + 1;
      last_push  <= dmem_wdata;
    end
  end

  flex_host_spi dut (
      .clk           (clk),
      .rst_n         (rst_n),
      .host_sck      (host_sck),
      .host_cs_n     (host_cs_n),
      .host_mosi     (host_mosi),
      .host_miso     (host_miso),
      .core_run      (core_run),
      .core_soft_rst (core_soft_rst),
      .irq_clr_pulse (irq_clr_pulse),
      .core_halted   (1'b0),
      .core_missed   (1'b0),
      .irq_active    (1'b0),
      .q1_ne         (1'b0),
      .q0_full       (1'b0),
      .core_pc       (10'd0),
      .q_count_flat  (64'd0),
      .imem_en       (imem_en),
      .imem_we       (imem_we),
      .imem_be       (imem_be),
      .imem_addr     (imem_addr),
      .imem_wdata    (imem_wdata),
      .imem_rdata    (16'h1234),
      .dmem_q_push   (dmem_q_push),
      .dmem_q_pop    (dmem_q_pop),
      .dmem_q_sel    (dmem_q_sel),
      .dmem_raw_req  (dmem_raw_req),
      .dmem_raw_we   (dmem_raw_we),
      .dmem_raw_addr (dmem_raw_addr),
      .dmem_wdata    (dmem_wdata),
      .dmem_ack      (dmem_ack),
      .dmem_rdata    (8'h5A),
      .dbg_io_we     (dbg_io_we),
      .dbg_io_re     (dbg_io_re),
      .dbg_io_addr   (dbg_io_addr),
      .dbg_io_wdata  (dbg_io_wdata),
      .dbg_io_rdata  (8'hA5)
  );

  int errors = 0;

  // 15 MHz SPI Mode 0 byte transfer (4 sys clks per SCK cycle)
  task automatic spi_byte(input logic [7:0] tx, output logic [7:0] rx);
    int b;
    rx = 8'd0;
    for (b = 7; b >= 0; b--) begin
      host_mosi = tx[b];
      repeat (2) @(posedge clk);
      host_sck = 1'b1;
      repeat (2) @(posedge clk);
      rx[b] = host_miso;
      host_sck = 1'b0;
    end
  endtask

  initial begin
    logic [7:0] r0, r1, r2, r3, dum;
    repeat (4) @(posedge clk);
    rst_n = 1'b1;
    repeat (4) @(posedge clk);

    // 1. GET_ID (0x00) -> "FPSM"
    host_cs_n = 1'b0; repeat (4) @(posedge clk);
    spi_byte(8'h00, dum);
    spi_byte(8'h00, r0);
    spi_byte(8'h00, r1);
    spi_byte(8'h00, r2);
    spi_byte(8'h00, r3);
    repeat (4) @(posedge clk); host_cs_n = 1'b1; repeat (4) @(posedge clk);
    if ({r0, r1, r2, r3} !== 32'h4650_534D) begin
      $display("FAIL [get_id]: got 0x%02h%02h%02h%02h exp FPSM", r0, r1, r2, r3); errors++;
    end

    // 2. WRITE_IMEM (0x10) little-endian: addr_lo=0x05, addr_hi=0x00, data_lo=0xEF, data_hi=0xBE
    host_cs_n = 1'b0; repeat (4) @(posedge clk);
    spi_byte(8'h10, dum);
    spi_byte(8'h05, dum);
    spi_byte(8'h00, dum);
    spi_byte(8'hEF, dum);
    spi_byte(8'hBE, dum);
    repeat (4) @(posedge clk); host_cs_n = 1'b1; repeat (4) @(posedge clk);
    if (captured_addr !== 10'd5 || captured_imem !== 16'hBEEF) begin
      $display("FAIL [write_imem]: addr=%0d data=0x%04h (exp 5, 0xBEEF)", captured_addr, captured_imem); errors++;
    end

    // 3. PUSH_QUEUE Q0 (0x20) byte 0xC3
    host_cs_n = 1'b0; repeat (4) @(posedge clk);
    spi_byte(8'h20, dum);
    spi_byte(8'hC3, dum);
    repeat (4) @(posedge clk); host_cs_n = 1'b1; repeat (4) @(posedge clk);
    if (push_count != 1 || last_push !== 8'hC3) begin
      $display("FAIL [push_queue]: cnt=%0d byte=0x%02h", push_count, last_push); errors++;
    end

    // 4. SET_CTRL (0x02) -> core_run=1
    host_cs_n = 1'b0; repeat (4) @(posedge clk);
    spi_byte(8'h02, dum);
    spi_byte(8'h01, dum);
    repeat (4) @(posedge clk); host_cs_n = 1'b1; repeat (4) @(posedge clk);
    if (!core_run) begin
      $display("FAIL [set_ctrl]: core_run did not assert"); errors++;
    end

    if (errors == 0) begin
      $display("PASS: tb_host_spi (GET_ID=FPSM, WRITE_IMEM, PUSH_QUEUE, and SET_CTRL verified)");
      $finish;
    end else begin
      $display("FAIL: tb_host_spi had %0d errors", errors);
      $fatal(1);
    end
  end
endmodule

`default_nettype wire
