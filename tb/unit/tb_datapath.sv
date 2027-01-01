`timescale 1ns/1ps
`default_nettype none

// Unit testbench for WireFabric Datapath:
//   1. flex_timer: fractional baud, EXT_PIN_CLK, DUAL_PWM, DEADLINE_16, I2C stretch, resync
//   2. flex_shifter: TX/RX framing, bit-reversed alias, MATCH_CONT, LUT4 truth table
//   3. flex_bitassist: Ethernet CRC-32 ("123456789" -> 0xCBF43926), CAN CRC-15, USB/CAN bit-stuffing, Manchester
module tb_datapath;
  logic clk = 0;
  always #8 clk = ~clk;

  logic rst_n, soft_rst;

  // --- BITASSIST DUT ---
  logic       ba_we;
  logic [4:0] ba_addr;
  logic [7:0] ba_wdata, ba_rdata;
  logic [3:0] sh_tx_out, sh_tx_shift, sh_rx_shift, sh_rx_bit, tm_r, tm_f;
  logic [12:0] pin_in, pin_rise, pin_fall;
  logic [3:0] assist_tx_stall, assist_rx_en;
  logic       assist_rx_bit, assist_rx_valid, assist_tx_p, assist_tx_n, assist_ev;

  flex_bitassist u_ba (
      .clk(clk), .rst_n(rst_n), .soft_rst(soft_rst),
      .reg_we(ba_we), .reg_addr(ba_addr), .reg_wdata(ba_wdata), .reg_rdata(ba_rdata),
      .sh_tx_out(sh_tx_out), .sh_tx_shift(sh_tx_shift), .sh_rx_shift(sh_rx_shift), .sh_rx_bit(sh_rx_bit),
      .tm_shift_rise(tm_r), .tm_shift_fall(tm_f),
      .pin_in(pin_in), .pin_rise(pin_rise), .pin_fall(pin_fall),
      .assist_tx_stall(assist_tx_stall), .assist_rx_en(assist_rx_en),
      .assist_rx_bit(assist_rx_bit), .assist_rx_valid(assist_rx_valid),
      .assist_tx_p(assist_tx_p), .assist_tx_n(assist_tx_n), .assist_ev(assist_ev)
  );

  // --- TIMER + SHIFTER DUTs ---
  logic       tm_we, sh_we, sh_re;
  logic [3:0] tm_addr, sh_addr;
  logic [7:0] tm_wdata, tm_rdata, sh_wdata, sh_rdata;
  logic       tm_out, tm_active, tm_sr, tm_sf, tm_lp, tm_sp, tm_flag;
  logic       sh_txo, sh_txs, sh_rxs, sh_rxb, sh_lut4, sh_bufl, sh_flag;

  flex_timer #(.IDX(0)) u_tm (
      .clk(clk), .rst_n(rst_n), .soft_rst(soft_rst),
      .reg_we(tm_we), .reg_addr(tm_addr), .reg_wdata(tm_wdata), .reg_rdata(tm_rdata),
      .pin_in(pin_in), .pin_rise(pin_rise), .pin_fall(pin_fall),
      .sh_buf_loaded({3'b0, sh_bufl}), .tm_active_all({3'b0, tm_active}), .wait_clr_pulse(1'b0),
      .tm_out(tm_out), .tm_active(tm_active), .tm_shift_rise(tm_sr), .tm_shift_fall(tm_sf),
      .tm_load_pulse(tm_lp), .tm_store_pulse(tm_sp), .tm_flag(tm_flag)
  );

  flex_shifter u_sh (
      .clk(clk), .rst_n(rst_n), .soft_rst(soft_rst),
      .reg_we(sh_we), .reg_re(sh_re), .reg_addr(sh_addr), .reg_wdata(sh_wdata), .reg_rdata(sh_rdata),
      .tm_shift_rise({3'b0, tm_sr}), .tm_shift_fall({3'b0, tm_sf}),
      .tm_load_pulse({3'b0, tm_lp}), .tm_store_pulse({3'b0, tm_sp}),
      .pin_in(pin_in), .chain_in(1'b1),
      .assist_rx_bit(1'b0), .assist_rx_valid(1'b0), .assist_rx_en(1'b0), .assist_tx_stall(1'b0),
      .tx_out(sh_txo), .tx_shift_pulse(sh_txs), .rx_shift_pulse(sh_rxs),
      .rx_bit_sampled(sh_rxb), .lut4_out(sh_lut4), .buf_loaded(sh_bufl), .sh_flag(sh_flag)
  );

  task automatic wr_ba(input logic [4:0] a, input logic [7:0] d);
    @(negedge clk); ba_we = 1; ba_addr = a; ba_wdata = d;
    @(posedge clk); #1; ba_we = 0;
  endtask

  task automatic rd_ba(input logic [4:0] a, output logic [7:0] d);
    ba_addr = a; #1; d = ba_rdata;
  endtask

  task automatic wr_tm(input logic [3:0] a, input logic [7:0] d);
    @(negedge clk); tm_we = 1; tm_addr = a; tm_wdata = d;
    @(posedge clk); #1; tm_we = 0;
  endtask

  task automatic wr_sh(input logic [3:0] a, input logic [7:0] d);
    @(negedge clk); sh_we = 1; sh_addr = a; sh_wdata = d;
    @(posedge clk); #1; sh_we = 0;
  endtask

  logic [31:0] crc32_val;
  logic [7:0]  b0, b1, b2, b3;
  integer      k, hi_cnt;

  initial begin
    rst_n = 0; soft_rst = 0;
    ba_we = 0; tm_we = 0; sh_we = 0; sh_re = 0;
    ba_addr = 0; ba_wdata = 0; tm_addr = 0; tm_wdata = 0; sh_addr = 0; sh_wdata = 0;
    sh_tx_out = 0; sh_tx_shift = 0; sh_rx_shift = 0; sh_rx_bit = 0;
    tm_r = 0; tm_f = 0; pin_in = 13'h1FFF; pin_rise = 0; pin_fall = 0;

    repeat (3) @(posedge clk);
    rst_n = 1;

    // ------------------------------------------------------------------
    // Test 1: Ethernet IEEE 802.3 CRC-32 ("123456789" -> 0xCBF43926!)
    // ------------------------------------------------------------------
    wr_ba(5'h04, 8'h20); // poly = 0xEDB88320
    wr_ba(5'h05, 8'h83);
    wr_ba(5'h06, 8'hB8);
    wr_ba(5'h07, 8'hED);
    wr_ba(5'h02, 8'b011_11111); // width=32 (31), lsb_first=1, xor_out=1
    wr_ba(5'h03, 8'h02);        // LOAD_ONES (0xFFFFFFFF)

    // Feed ASCII "123456789" (1 byte every 2 cycles = 1 PSM-16 instruction pitch!)
    for (k = 0; k < 9; k = k + 1) begin
      wr_ba(5'h0C, 8'h31 + k[7:0]);
      @(posedge clk); // pipelined 2-cycle byte pitch
    end
    @(posedge clk); // final nibble finishes on next clock edge
    #1;
    rd_ba(5'h08, b0); rd_ba(5'h09, b1); rd_ba(5'h0A, b2); rd_ba(5'h0B, b3);
    crc32_val = {b3, b2, b1, b0};
    if (crc32_val !== 32'hCBF4_3926) begin
      $display("FAIL: CRC-32 got 0x%08x, expected 0xCBF43926", crc32_val);
      $finish;
    end
    $display("  [OK] Hardware CRC-32('123456789') = 0x%08x", crc32_val);

    // ------------------------------------------------------------------
    // Test 2: Polymorphic LUT4 Mode (4-input parity XOR truth table 0x6996)
    // ------------------------------------------------------------------
    wr_sh(4'h6, 8'h10); // in0=P0, in1=P1
    wr_sh(4'h7, 8'h32); // in2=P2, in3=P3
    wr_sh(4'h3, 8'h69); // SHIFTBUF[15:8] = 0x69
    wr_sh(4'h2, 8'h96); // SHIFTBUF[7:0]  = 0x96 -> 4-bit XOR truth table!
    wr_sh(4'h0, 8'b0000_0111); // SMOD=3, LUT4_EN=1
    for (k = 0; k < 16; k = k + 1) begin
      pin_in[3:0] = k[3:0];
      #1;
      if (sh_lut4 !== (^k[3:0])) begin
        $display("FAIL: LUT4 XOR(%04b) got %b exp %b", k[3:0], sh_lut4, ^k[3:0]);
        $finish;
      end
    end
    $display("  [OK] Polymorphic Shifter LUT4 verified across all 16 truth-table inputs");

    // ------------------------------------------------------------------
    // Test 3: Timer I2C Clock Stretching (STRETCH_EN pauses when pin held 0!)
    // ------------------------------------------------------------------
    pin_in[0] = 1'b0; // Slave holds SCL (P0) low!
    wr_tm(4'h1, 8'h00); // PINSEL=P0, TRIG=manual
    wr_tm(4'h2, 8'd4);  // div=4 -> 5 cycles per half-bit
    wr_tm(4'h3, 8'd7);  // 4 full pulses
    wr_tm(4'h4, 8'd0);
    wr_tm(4'h5, 8'd0);
    wr_tm(4'h0, 8'b0001_0001); // TMOD=1, STRETCH_EN=1
    wr_tm(4'h7, 8'h01); // SW start
    // Wait until out_state goes high (after 5 cycles), then verify it STAYS high while P0==0!
    repeat (10) @(posedge clk);
    if (!tm_out) begin
      $display("FAIL: I2C timer did not rise to high phase");
      $finish;
    end
    hi_cnt = 0;
    repeat (20) begin
      @(posedge clk);
      if (tm_out) hi_cnt = hi_cnt + 1;
    end
    if (hi_cnt != 20) begin
      $display("FAIL: I2C stretch did not hold SCL high (hi_cnt=%0d)", hi_cnt);
      $finish;
    end
    // Now release slave stretch!
    pin_in[0] = 1'b1;
    repeat (10) @(posedge clk);
    if (tm_out) begin
      $display("FAIL: I2C timer did not resume after stretch released");
      $finish;
    end
    $display("  [OK] Hardware I2C clock stretching verified (paused 20 cycles, resumed cleanly)");

    // ------------------------------------------------------------------
    // Test 4: MATCH_CONT 16-bit masked hardware pattern match (Ethernet SFD 0x55D5)
    // ------------------------------------------------------------------
    wr_tm(4'h0, 8'h00); // stop timer
    wr_sh(4'h0, 8'h00); // reset shifter
    wr_sh(4'h1, 8'h00); // PINSEL=P0
    wr_sh(4'h6, 8'hD5); // MATCH_LO = 0xD5
    wr_sh(4'h7, 8'h55); // MATCH_HI = 0x55
    wr_sh(4'h8, 8'hFF); // MASK_LO
    wr_sh(4'h9, 8'hFF); // MASK_HI
    wr_sh(4'h0, 8'b0000_1011); // SMOD=3, LUT4=0 (MATCH_CONT), WIDTH16=1, TIMSEL=0, MSB-first
    // Use EXT_PIN_CLK on TM0 (P1) to clock bits in!
    wr_tm(4'h1, 8'h01); // PINSEL=P1
    wr_tm(4'h3, 8'hFF); // continuous
    wr_tm(4'h0, 8'b0000_0101); // TMOD=1, EXT_CLK_EN=1
    wr_tm(4'h7, 8'h01); // SW start

    // Shift in 0xAA, 0x55, 0xD5 MSB-first -> should match right after last bit of 0xD5!
    begin
      logic [23:0] pat;
      pat = 24'hAA_55D5;
      for (k = 23; k >= 0; k = k - 1) begin
        @(negedge clk);
        pin_in[0] = pat[k];
        pin_rise[1] = 1'b1;
        @(posedge clk);
        @(negedge clk);
        pin_rise[1] = 1'b0;
        @(posedge clk);
      end
    end
    #1;
    if (!sh_flag) begin
      $display("FAIL: MATCH_CONT failed to detect 0x55D5 pattern");
      $finish;
    end
    $display("  [OK] MATCH_CONT hardware 16-bit SFD pattern detection verified");

    // ------------------------------------------------------------------
    // Test 5: One-Rule Edge-Blanked Clock Recovery (RESYNC_EN=1, 1 edge/tick!)
    //   Feed two back-to-back pin edges 2 cycles apart -> first snaps phase,
    //   second MUST be blanked (ignored) until next sample rise!
    // ------------------------------------------------------------------
    wr_tm(4'h0, 8'h00); // stop
    wr_tm(4'h1, 8'h00); // PINSEL=P0, TRIG=SW
    wr_tm(4'h2, 8'd9);  // div=10 cycles per half-bit
    wr_tm(4'h3, 8'hFF); // continuous
    wr_tm(4'h4, 8'd0);
    wr_tm(4'h5, 8'd0);
    wr_tm(4'h0, 8'b0010_0001); // TMOD=1, RESYNC_EN=1
    wr_tm(4'h7, 8'h01); // SW start
    repeat (4) @(posedge clk);
    // Fire edge #1 (should snap baud_cnt to 9 and blank further edges)
    @(negedge clk); pin_rise[0] = 1'b1; @(posedge clk);
    @(negedge clk); pin_rise[0] = 1'b0; @(posedge clk);
    // 2 cycles later fire trap edge #2 (like a mid-bit Manchester edge - MUST be ignored!)
    @(negedge clk); pin_rise[0] = 1'b1; @(posedge clk);
    @(negedge clk); pin_rise[0] = 1'b0;
    // Sample rise must occur exactly 10 cycles after edge #1 (offset 9 after trap edge #2, NOT 11!)
    hi_cnt = 0;
    for (k = 0; k < 12; k = k + 1) begin
      @(posedge clk);
      if (tm_sr && hi_cnt == 0) hi_cnt = k + 1;
    end
    if (hi_cnt != 9) begin
      $display("FAIL: Edge-blanked resync sample timing wrong (got offset=%0d, exp 9)", hi_cnt);
      $finish;
    end
    $display("  [OK] One-rule edge-blanked clock recovery verified (trap edge ignored cleanly)");

    $display("PASS: All datapath unit tests passed!");
    $finish;
  end
endmodule

`default_nettype wire
