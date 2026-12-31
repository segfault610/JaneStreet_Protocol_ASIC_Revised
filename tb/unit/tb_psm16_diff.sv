`timescale 1ns/1ps
`default_nettype none

module tb_psm16_diff;
  logic        clk = 0;
  always #8 clk = ~clk;

  logic        rst_n, soft_rst, run;
  logic        imem_en;
  logic [9:0]  imem_addr;
  logic [15:0] imem_rdata;
  logic        io_re, io_we;
  logic [7:0]  io_addr, io_wdata, io_rdata;
  logic        q_ld, q_st, q_auto_inc;
  logic [2:0]  q_sel;
  logic [7:0]  q_wdata, q_rdata;
  logic [3:0]  tm_clr_pulse;
  logic [9:0]  pc_out;
  logic [3:0]  flags_out;
  logic        halted_out, irq_pulse, dmem_busy;

  logic [15:0] imem [0:1023];
  always_ff @(posedge clk) begin
    if (imem_en) imem_rdata <= imem[imem_addr];
  end

  // Simple scratch & queue harness matching gen_psm_vectors.py
  logic [7:0] scratch [0:7];
  logic [7:0] qmem [0:3][0:255];
  int         qhead [0:3], qtail [0:3];

  assign io_rdata = (io_addr >= 8'h10 && io_addr <= 8'h17) ? scratch[io_addr[2:0]] : 8'd0;

  always_ff @(posedge clk) begin
    if (io_we && io_addr >= 8'h10 && io_addr <= 8'h17)
      scratch[io_addr[2:0]] <= io_wdata;
    if (q_ld) begin
      int qi;
      qi = q_sel[1:0];
      if (qhead[qi] > qtail[qi]) begin
        q_rdata <= qmem[qi][qtail[qi] & 255];
        if (q_auto_inc) qtail[qi] <= qtail[qi] + 1;
      end else begin
        q_rdata <= 8'd0;
      end
    end
    if (q_st) begin
      int qi;
      qi = q_sel[1:0];
      if (q_auto_inc) begin
        qmem[qi][qhead[qi] & 255] <= q_wdata;
        qhead[qi] <= qhead[qi] + 1;
      end else if (qhead[qi] > qtail[qi]) begin
        qmem[qi][(qhead[qi] - 1) & 255] <= q_wdata;
      end
    end
  end

  flex_psm16 dut (
      .clk         (clk),
      .rst_n       (rst_n),
      .soft_rst    (soft_rst),
      .run         (run),
      .imem_en     (imem_en),
      .imem_addr   (imem_addr),
      .imem_rdata  (imem_rdata),
      .io_re       (io_re),
      .io_we       (io_we),
      .io_addr     (io_addr),
      .io_wdata    (io_wdata),
      .io_rdata    (io_rdata),
      .q_ld        (q_ld),
      .q_st        (q_st),
      .q_auto_inc  (q_auto_inc),
      .q_sel       (q_sel),
      .q_wdata     (q_wdata),
      .q_rdata     (q_rdata),
      .ev_bank0    (8'd0),
      .ev_bank1    (8'd0),
      .ev_bank2    (8'd0),
      .ev_bank3    (8'd0),
      .pin_in      (13'd0),
      .tm_clr_pulse(tm_clr_pulse),
      .pc_out      (pc_out),
      .flags_out   (flags_out),
      .halted_out  (halted_out),
      .irq_pulse   (irq_pulse),
      .dmem_busy   (dmem_busy)
  );

  integer fd, n_progs, p, n_words, w, n_steps, s, rc;
  logic [15:0] word_tmp;
  logic [9:0]  exp_pc;
  logic [3:0]  exp_flags;
  logic        exp_halt;
  logic [63:0] exp_regs, got_regs;
  int          total_cycles = 0;

  initial begin
    rst_n = 0; soft_rst = 0; run = 0;
    fd = $fopen("psm_vectors.txt", "r");
    if (fd == 0) begin
      $display("FAIL: cannot open psm_vectors.txt");
      $finish;
    end
    rc = $fscanf(fd, "%d\n", n_progs);
    for (p = 0; p < n_progs; p = p + 1) begin
      rc = $fscanf(fd, "%d\n", n_words);
      for (w = 0; w < 1024; w = w + 1) imem[w] = 16'h0000;
      for (w = 0; w < n_words; w = w + 1) begin
        rc = $fscanf(fd, "%h\n", word_tmp);
        imem[w] = word_tmp;
      end
      // Reset scratch and queues
      for (w = 0; w < 8; w = w + 1) scratch[w] = 8'd0;
      for (w = 0; w < 4; w = w + 1) begin
        qhead[w] = 64;
        qtail[w] = 0;
        for (s = 0; s < 64; s = s + 1) qmem[w][s] = (w * 17 + s) & 8'hFF;
      end

      rst_n = 0; run = 0;
      @(posedge clk); @(posedge clk);
      rst_n = 1; run = 1;

      rc = $fscanf(fd, "%d\n", n_steps);
      for (s = 0; s < n_steps; s = s + 1) begin
        rc = $fscanf(fd, "%h %h %d %h\n", exp_pc, exp_flags, exp_halt, exp_regs);
        @(posedge clk); #1;
        got_regs = {dut.regs[7], dut.regs[6], dut.regs[5], dut.regs[4],
                    dut.regs[3], dut.regs[2], dut.regs[1], dut.regs[0]};
        if (pc_out !== exp_pc || flags_out !== exp_flags || halted_out !== exp_halt || got_regs !== exp_regs) begin
          $display("FAIL prog=%0d cyc=%0d: got pc=%03x fl=%x h=%b regs=%016x | exp pc=%03x fl=%x h=%b regs=%016x",
                   p, s, pc_out, flags_out, halted_out, got_regs, exp_pc, exp_flags, exp_halt, exp_regs);
          $finish;
        end
        total_cycles = total_cycles + 1;
      end
    end
    $fclose(fd);
    $display("PASS: PSM-16 differential test matched %0d programs (%0d cycles) bit-for-bit!", n_progs, total_cycles);
    $finish;
  end
endmodule

`default_nettype wire
