/*
 * Per-Block Unit Testbench: flex_dmem_queues (8 Virtual Ring Queues + Zero-Stall Arbiter)
 * Verifies:
 *   1. Host push + PSM pop FIFO ordering
 *   2. 16-byte ring overflow guard (pushing 20 bytes retains first 16 intact)
 *   3. Empty pop underflow guard (count stays 0)
 *   4. Zero-stall simultaneous PSM + Host collision (PSM wins immediately, Host acks next cycle)
 */
`timescale 1ns/1ps
`default_nettype none

module tb_dmem_queues;
  logic        clk = 1'b0;
  logic        rst_n = 1'b0;
  logic        psm_ld = 1'b0, psm_st = 1'b0, psm_auto_inc = 1'b1;
  logic [2:0]  psm_qsel = 3'd0;
  logic [7:0]  psm_wdata = 8'd0, psm_rdata;
  logic        io_we = 1'b0;
  logic [4:0]  io_addr = 5'd0;
  logic [7:0]  io_wdata = 8'd0, io_rdata;
  logic        host_q_push = 1'b0, host_q_pop = 1'b0, host_raw_req = 1'b0, host_raw_we = 1'b0;
  logic [2:0]  host_q_sel = 3'd0;
  logic [10:0] host_raw_addr = 11'd0;
  logic [7:0]  host_wdata = 8'd0, host_rdata;
  logic        host_ack;
  logic [7:0]  q_not_empty, q_full, q_count_0, q_count_1;
  logic [63:0] q_count_flat;

  always #5 clk = ~clk;

  flex_dmem_queues dut (
      .clk           (clk),
      .rst_n         (rst_n),
      .soft_rst      (1'b0),
      .psm_ld        (psm_ld),
      .psm_st        (psm_st),
      .psm_auto_inc  (psm_auto_inc),
      .psm_qsel      (psm_qsel),
      .psm_wdata     (psm_wdata),
      .psm_rdata     (psm_rdata),
      .io_we         (io_we),
      .io_addr       (io_addr),
      .io_wdata      (io_wdata),
      .io_rdata      (io_rdata),
      .host_q_push   (host_q_push),
      .host_q_pop    (host_q_pop),
      .host_q_sel    (host_q_sel),
      .host_raw_req  (host_raw_req),
      .host_raw_we   (host_raw_we),
      .host_raw_addr (host_raw_addr),
      .host_wdata    (host_wdata),
      .host_ack      (host_ack),
      .host_rdata    (host_rdata),
      .q_not_empty   (q_not_empty),
      .q_full        (q_full),
      .q_count_0     (q_count_0),
      .q_count_1     (q_count_1),
      .q_count_flat  (q_count_flat)
  );

  int errors = 0;

  initial begin
    int i;
    repeat (3) @(posedge clk);
    rst_n = 1'b1;

    // 1. Configure Q0 as 16-byte ring (size_code=0, base_blk=0) via Q0_CFG (offset 0x02)
    @(negedge clk); io_we = 1'b1; io_addr = 5'h02; io_wdata = 8'h00;
    @(posedge clk); #1; io_we = 1'b0;

    // 2. Push 20 bytes into 16-byte Q0 -> last 4 must drop without corrupting first 16!
    for (i = 0; i < 20; i++) begin
      @(negedge clk); host_q_push = 1'b1; host_q_sel = 3'd0; host_wdata = 8'hA0 + i[7:0];
      @(posedge clk); #1; host_q_push = 1'b0;
    end
    if (!q_full[0] || q_count_0 !== 8'd16) begin
      $display("FAIL [overflow_guard]: q_full=%b q_count_0=%0d (exp 1, 16)", q_full[0], q_count_0); errors++;
    end

    // 3. Simultaneous collision: PSM ST to Q1 while Host POPs Q0 -> PSM wins cycle 0, Host acks cycle 1
    @(negedge clk);
    psm_st = 1'b1; psm_qsel = 3'd1; psm_wdata = 8'h77;
    host_q_pop = 1'b1; host_q_sel = 3'd0;
    #1;
    if (host_ack !== 1'b0) begin
      $display("FAIL [arbiter]: host_ack should be 0 when PSM accesses DMEM"); errors++;
    end
    @(posedge clk); #1;
    psm_st = 1'b0;
    #1;
    if (host_ack !== 1'b1) begin
      $display("FAIL [arbiter]: host_ack should assert immediately once PSM releases"); errors++;
    end
    @(posedge clk); #1;
    host_q_pop = 1'b0;
    if (host_rdata !== 8'hA0 || q_count_1 !== 8'd1) begin
      $display("FAIL [arbiter_data]: host_rdata=0x%02h q_count_1=%0d", host_rdata, q_count_1); errors++;
    end

    // 4. Drain remaining 15 bytes via PSM LD and verify exact order 0xA1..0xAF
    for (i = 1; i < 16; i++) begin
      @(negedge clk); psm_ld = 1'b1; psm_qsel = 3'd0;
      @(posedge clk); #1; psm_ld = 1'b0;
      if (psm_rdata !== (8'hA0 + i[7:0])) begin
        $display("FAIL [fifo_order]: idx=%0d got 0x%02h exp 0x%02h", i, psm_rdata, 8'hA0 + i[7:0]); errors++;
      end
    end
    if (q_not_empty[0] || q_count_0 !== 8'd0) begin
      $display("FAIL [drain]: expected empty Q0, count=%0d", q_count_0); errors++;
    end

    // 5. Pop empty Q0 -> count must stay 0
    @(negedge clk); host_q_pop = 1'b1; host_q_sel = 3'd0;
    @(posedge clk); #1; host_q_pop = 1'b0;
    if (q_count_0 !== 8'd0) begin
      $display("FAIL [underflow]: count=%0d after empty pop", q_count_0); errors++;
    end

    if (errors == 0) begin
      $display("PASS: tb_dmem_queues (16B overflow guard, empty guard, zero-stall arbitration verified)");
      $finish;
    end else begin
      $display("FAIL: tb_dmem_queues had %0d errors", errors);
      $fatal(1);
    end
  end
endmodule

`default_nettype wire
