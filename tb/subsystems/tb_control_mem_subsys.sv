/*
 * Subsystem Integration Testbench 2: Control & Memory Plane
 * Tests flex_host_spi + flex_imem + flex_psm16 + flex_dmem_queues + flex_sys_regs together:
 *   1. Host loads a 6-instruction PSM-16 program via SPI WRITE_IMEM:
 *        WAIT EV1, 0x10      ; wait for Q0 not-empty
 *        LD   r0, Q0++       ; pop byte from Q0
 *        BITREV r0           ; reverse bits
 *        XOR  r0, 0x5A       ; scramble
 *        ST   r0, Q1++       ; push to Q1 (asserts host_irq!)
 *        JMP  0              ; loop
 *   2. Host pushes 4 bytes into Q0, releases core_run, waits for host_irq, and pops all 4 from Q1.
 */
`timescale 1ns/1ps
`default_nettype none

module tb_control_mem_subsys;
  logic        clk = 1'b0;
  logic        rst_n = 1'b0;
  logic        host_sck = 1'b0, host_cs_n = 1'b1, host_mosi = 1'b0;
  logic        host_miso, host_irq;

  always #5 clk = ~clk;

  logic        core_run, core_soft_rst, irq_clr_pulse, core_halted, core_irq_pulse, dmem_busy;
  logic [9:0]  core_pc;
  logic [3:0]  core_flags;
  logic        host_imem_en, host_imem_we, psm_imem_en;
  logic [1:0]  host_imem_be;
  logic [9:0]  host_imem_addr, psm_imem_addr;
  logic [15:0] host_imem_wdata, imem_rdata;
  logic        host_q_push, host_q_pop, host_raw_req, host_raw_we, host_dmem_ack;
  logic [2:0]  host_q_sel, psm_q_sel;
  logic [10:0] host_raw_addr;
  logic [7:0]  host_dmem_wdata, host_dmem_rdata, psm_q_wdata, psm_q_rdata;
  logic        psm_q_ld, psm_q_st, psm_q_inc;
  logic [7:0]  q_not_empty, q_full, q_count_0, q_count_1;
  logic [63:0] q_count_flat;
  logic        dbg_io_we, dbg_io_re, psm_io_re, psm_io_we;
  logic [7:0]  dbg_io_addr, dbg_io_wdata, psm_io_addr, psm_io_wdata, sys_rdata, q_rdata;
  logic [7:0]  gpio_out_lo, gpio_oe_lo;
  logic [5:0]  gpio_out_hi;
  logic [3:0]  tm_clr_pulse;

  wire        io_re    = core_run ? psm_io_re    : dbg_io_re;
  wire        io_we    = core_run ? psm_io_we    : dbg_io_we;
  wire [7:0]  io_addr  = core_run ? psm_io_addr  : dbg_io_addr;
  wire [7:0]  io_wdata = core_run ? psm_io_wdata : dbg_io_wdata;
  wire [7:0]  io_rdata = (io_addr[7:5] == 3'b000) ? sys_rdata : q_rdata;
  wire [7:0]  ev_bank1 = {q_not_empty[3:0], 4'd0};

  flex_imem u_imem (
      .clk  (clk),
      .en   (core_run ? psm_imem_en   : host_imem_en),
      .we   (core_run ? 1'b0          : host_imem_we),
      .be   (core_run ? 2'b00         : host_imem_be),
      .addr (core_run ? psm_imem_addr : host_imem_addr),
      .wdata(host_imem_wdata),
      .rdata(imem_rdata)
  );

  flex_sys_regs u_sys (
      .clk            (clk),
      .rst_n          (rst_n),
      .soft_rst       (core_soft_rst),
      .reg_we         (io_we && io_addr[7:5] == 3'b000),
      .reg_re         (io_re && io_addr[7:5] == 3'b000),
      .reg_addr       (io_addr[4:0]),
      .reg_wdata      (io_wdata),
      .reg_rdata      (sys_rdata),
      .ev_bank0       (8'd0),
      .ev_bank1       (ev_bank1),
      .ev_bank2       (8'd0),
      .core_flags     (core_flags),
      .pin_sync       (13'd0),
      .q1_ne          (q_not_empty[1]),
      .core_irq_pulse (core_irq_pulse),
      .irq_clr_pulse  (irq_clr_pulse),
      .gpio_out_lo    (gpio_out_lo),
      .gpio_out_hi    (gpio_out_hi),
      .gpio_oe_lo     (gpio_oe_lo),
      .host_irq       (host_irq)
  );

  flex_psm16 u_core (
      .clk          (clk),
      .rst_n        (rst_n),
      .soft_rst     (core_soft_rst),
      .run          (core_run),
      .imem_en      (psm_imem_en),
      .imem_addr    (psm_imem_addr),
      .imem_rdata   (imem_rdata),
      .io_re        (psm_io_re),
      .io_we        (psm_io_we),
      .io_addr      (psm_io_addr),
      .io_wdata     (psm_io_wdata),
      .io_rdata     (io_rdata),
      .q_ld         (psm_q_ld),
      .q_st         (psm_q_st),
      .q_auto_inc   (psm_q_inc),
      .q_sel        (psm_q_sel),
      .q_wdata      (psm_q_wdata),
      .q_rdata      (psm_q_rdata),
      .ev_bank0     (8'd0),
      .ev_bank1     (ev_bank1),
      .ev_bank2     (8'd0),
      .ev_bank3     (8'd0),
      .pin_in       (13'd0),
      .tm_clr_pulse (tm_clr_pulse),
      .pc_out       (core_pc),
      .flags_out    (core_flags),
      .halted_out   (core_halted),
      .irq_pulse    (core_irq_pulse),
      .dmem_busy    (dmem_busy)
  );

  flex_dmem_queues u_queues (
      .clk          (clk),
      .rst_n        (rst_n),
      .soft_rst     (core_soft_rst),
      .psm_ld       (psm_q_ld),
      .psm_st       (psm_q_st),
      .psm_auto_inc (psm_q_inc),
      .psm_qsel     (psm_q_sel),
      .psm_wdata    (psm_q_wdata),
      .psm_rdata    (psm_q_rdata),
      .io_we        (io_we && io_addr[7:5] == 3'b110),
      .io_addr      (io_addr[4:0]),
      .io_wdata     (io_wdata),
      .io_rdata     (q_rdata),
      .host_q_push  (host_q_push),
      .host_q_pop   (host_q_pop),
      .host_q_sel   (host_q_sel),
      .host_raw_req (host_raw_req),
      .host_raw_we  (host_raw_we),
      .host_raw_addr(host_raw_addr),
      .host_wdata   (host_dmem_wdata),
      .host_ack     (host_dmem_ack),
      .host_rdata   (host_dmem_rdata),
      .q_not_empty  (q_not_empty),
      .q_full       (q_full),
      .q_count_0    (q_count_0),
      .q_count_1    (q_count_1),
      .q_count_flat (q_count_flat)
  );

  flex_host_spi u_host (
      .clk          (clk),
      .rst_n        (rst_n),
      .host_sck     (host_sck),
      .host_cs_n    (host_cs_n),
      .host_mosi    (host_mosi),
      .host_miso    (host_miso),
      .core_run     (core_run),
      .core_soft_rst(core_soft_rst),
      .irq_clr_pulse(irq_clr_pulse),
      .core_halted  (core_halted),
      .core_missed  (core_flags[3]),
      .irq_active   (host_irq),
      .q1_ne        (q_not_empty[1]),
      .q0_full      (q_full[0]),
      .core_pc      (core_pc),
      .q_count_flat (q_count_flat),
      .imem_en      (host_imem_en),
      .imem_we      (host_imem_we),
      .imem_be      (host_imem_be),
      .imem_addr    (host_imem_addr),
      .imem_wdata   (host_imem_wdata),
      .imem_rdata   (imem_rdata),
      .dmem_q_push  (host_q_push),
      .dmem_q_pop   (host_q_pop),
      .dmem_q_sel   (host_q_sel),
      .dmem_raw_req (host_raw_req),
      .dmem_raw_we  (host_raw_we),
      .dmem_raw_addr(host_raw_addr),
      .dmem_wdata   (host_dmem_wdata),
      .dmem_ack     (host_dmem_ack),
      .dmem_rdata   (host_dmem_rdata),
      .dbg_io_we    (dbg_io_we),
      .dbg_io_re    (dbg_io_re),
      .dbg_io_addr  (dbg_io_addr),
      .dbg_io_wdata (dbg_io_wdata),
      .dbg_io_rdata (io_rdata)
  );

  int errors = 0;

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

  function automatic logic [7:0] bitrev8(input logic [7:0] v);
    bitrev8 = {v[0], v[1], v[2], v[3], v[4], v[5], v[6], v[7]};
  endfunction

  initial begin
    logic [15:0] prog [0:5];
    logic [7:0]  inp [0:3];
    logic [7:0]  dum, got, exp;
    int i;

    prog[0] = 16'h7110; // WAIT EV1, 0x10 (Q0 not-empty)
    prog[1] = 16'h6008; // LD   r0, Q0++
    prog[2] = 16'h900B; // BITREV r0
    prog[3] = 16'h185A; // XOR  r0, 0x5A
    prog[4] = 16'h6809; // ST   r0, Q1++
    prog[5] = 16'hA000; // JMP  0

    inp[0] = 8'h12; inp[1] = 8'h34; inp[2] = 8'hAB; inp[3] = 8'hF0;

    repeat (4) @(posedge clk);
    rst_n = 1'b1;
    repeat (4) @(posedge clk);

    // 1. Load 6-word program via Host SPI WRITE_IMEM (little-endian addr & data)
    host_cs_n = 1'b0; repeat (4) @(posedge clk);
    spi_byte(8'h10, dum); spi_byte(8'h00, dum); spi_byte(8'h00, dum);
    for (i = 0; i < 6; i++) begin
      spi_byte(prog[i][7:0],  dum);
      spi_byte(prog[i][15:8], dum);
    end
    repeat (4) @(posedge clk); host_cs_n = 1'b1; repeat (4) @(posedge clk);

    // 2. Push 4 payload bytes into Q0
    host_cs_n = 1'b0; repeat (4) @(posedge clk);
    spi_byte(8'h20, dum);
    for (i = 0; i < 4; i++) spi_byte(inp[i], dum);
    repeat (4) @(posedge clk); host_cs_n = 1'b1; repeat (4) @(posedge clk);

    // 3. Start PSM-16 core (SET_CTRL = 0x01)
    host_cs_n = 1'b0; repeat (4) @(posedge clk);
    spi_byte(8'h02, dum); spi_byte(8'h01, dum);
    repeat (4) @(posedge clk); host_cs_n = 1'b1;

    // 4. Wait for PSM-16 to process all 4 bytes and assert host_irq
    repeat (120) @(posedge clk);
    if (!host_irq || q_count_1 !== 8'd4) begin
      $display("FAIL [ctrl_mem]: irq=%b q1_cnt=%0d (exp 1, 4)", host_irq, q_count_1); errors++;
    end

    // 5. Pop all 4 transformed bytes from Q1 via Host SPI POP_QUEUE (0x31)
    host_cs_n = 1'b0; repeat (4) @(posedge clk);
    spi_byte(8'h31, dum);
    spi_byte(8'h00, dum); // 1 dummy byte for DMEM read latency
    for (i = 0; i < 4; i++) begin
      spi_byte(8'h00, got);
      exp = bitrev8(inp[i]) ^ 8'h5A;
      if (got !== exp) begin
        $display("FAIL [ctrl_mem_data]: idx=%0d got 0x%02h exp 0x%02h", i, got, exp); errors++;
      end
    end
    repeat (4) @(posedge clk); host_cs_n = 1'b1;

    if (errors == 0) begin
      $display("PASS: tb_control_mem_subsys (Host SPI -> IMEM -> PSM-16 -> DMEM Queues -> IRQ verified)");
      $finish;
    end else begin
      $display("FAIL: tb_control_mem_subsys had %0d errors", errors);
      $fatal(1);
    end
  end
endmodule

`default_nettype wire
