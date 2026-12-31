/*
 * Copyright (c) 2026 segfault610
 * SPDX-License-Identifier: Apache-2.0
 *
 * Output-Centric Pin Ownership Matrix & 2-FF Input Synchronizers (ports 0xE0..0xFF):
 *   - 19 Protocol Pins: P0..P7 (uio[7:0] bidir/OD), P8..P12 (ui_in[7:3] in), P13..P18 (uo_out[7:2] out)
 *   - 2-FF metastability synchronizer + rising/falling edge detector on all 13 inputs (P0..P12)
 *   - Output-centric ownership: each output pad selects ONE owner -> mutual exclusion by construction!
 *   - Open-drain guarantee: when OD_EN=1 on P0..P7, pad NEVER drives 1 (uio_out=0, uio_oe=oe_en & ~val)
 *   - 4 programmable Pin Edge Event latches (PIN_EV0..3) feeding WAIT_EV
 */
`default_nettype none

module flex_pinmux (
    input  wire logic        clk,
    input  wire logic        rst_n,
    input  wire logic        soft_rst,

    // Register interface (local offset 0x00..0x1F = 0xE0..0xFF)
    input  wire logic        reg_we,
    input  wire logic [4:0]  reg_addr,
    input  wire logic [7:0]  reg_wdata,
    output logic [7:0]       reg_rdata,

    // Direct GPIO inputs from SYS block
    input  wire logic [7:0]  gpio_out_lo, // P0..P7
    input  wire logic [5:0]  gpio_out_hi, // P13..P18
    input  wire logic [7:0]  gpio_oe_lo,  // P0..P7

    // Datapath signal sources
    input  wire logic [3:0]  sh_tx_out,
    input  wire logic [3:0]  tm_out,
    input  wire logic        assist_tx_p,
    input  wire logic        assist_tx_n,
    input  wire logic [3:0]  lut4_out,

    // Physical Tiny Tapeout protocol pins
    input  wire logic [7:0]  uio_in,      // P0..P7 raw inputs
    input  wire logic [4:0]  ui_proto_in, // P8..P12 raw inputs (ui_in[7:3])
    output logic [7:0]       uio_out,     // P0..P7 outputs
    output logic [7:0]       uio_oe,      // P0..P7 output enables
    output logic [5:0]       uo_proto_out,// P13..P18 outputs (uo_out[7:2])

    // Synchronized inputs, edges, and pin events to core/timers/shifters
    output logic [12:0]      pin_sync,
    output logic [12:0]      pin_rise,
    output logic [12:0]      pin_fall,
    output logic [3:0]       pin_ev_flags
);
  // 2-FF input synchronizer + 1-cycle previous sample for edge detection
  logic [12:0] sync1, sync2, sync_prev;
  wire  [12:0] raw_in = {ui_proto_in, uio_in};

  assign pin_sync = sync2;
  assign pin_rise =  sync2 & ~sync_prev;
  assign pin_fall = ~sync2 &  sync_prev;

  // Per-output-pin config registers: [0..7] = P0..P7, [8..13] = P13..P18
  // Format: [3:0] OUT_SEL, [4] OD_EN, [5] OUT_INV, [6] OE_EN
  logic [7:0] pin_cfg [0:13];

  // 4 programmable pin edge event detectors: [3:0] pinsel, [5:4] mode (0=off,1=rise,2=fall,3=both)
  logic [7:0] ev_cfg [0:3];
  logic [3:0] ev_stat;

  assign pin_ev_flags = ev_stat;

  // Output signal selector helper
  function automatic logic select_src(
      input logic [3:0] sel,
      input logic       gpio_bit,
      input logic [3:0] sh,
      input logic [3:0] tm,
      input logic       ap,
      input logic       an,
      input logic [3:0] lut
  );
    case (sel)
      flex_pkg::OUT_GPIO:     select_src = gpio_bit;
      flex_pkg::OUT_SH0:      select_src = sh[0];
      flex_pkg::OUT_SH1:      select_src = sh[1];
      flex_pkg::OUT_SH2:      select_src = sh[2];
      flex_pkg::OUT_SH3:      select_src = sh[3];
      flex_pkg::OUT_TM0:      select_src = tm[0];
      flex_pkg::OUT_TM1:      select_src = tm[1];
      flex_pkg::OUT_TM2:      select_src = tm[2];
      flex_pkg::OUT_TM3:      select_src = tm[3];
      flex_pkg::OUT_ASSIST_P: select_src = ap;
      flex_pkg::OUT_ASSIST_N: select_src = an;
      flex_pkg::OUT_LUT0:     select_src = lut[0];
      flex_pkg::OUT_LUT1:     select_src = lut[1];
      flex_pkg::OUT_LUT2:     select_src = lut[2];
      flex_pkg::OUT_LUT3:     select_src = lut[3];
      default:                select_src = 1'b0;
    endcase
  endfunction

  // Bidirectional P0..P7 output & open-drain enforcement
  genvar b;
  generate
    for (b = 0; b < 8; b = b + 1) begin : gen_bidir
      wire [3:0] sel    = pin_cfg[b][3:0];
      wire       od_en  = pin_cfg[b][4];
      wire       inv    = pin_cfg[b][5];
      wire       oe_en  = pin_cfg[b][6];
      wire       raw_v  = select_src(sel, gpio_out_lo[b], sh_tx_out, tm_out, assist_tx_p, assist_tx_n, lut4_out);
      wire       val    = raw_v ^ inv;
      wire       act_oe = (sel == flex_pkg::OUT_HIZ) ? 1'b0 :
                          (sel == flex_pkg::OUT_GPIO) ? gpio_oe_lo[b] : oe_en;
      // Strict open-drain invariant: when od_en=1, uio_out is ALWAYS 0, and oe drives low only when val==0!
      assign uio_out[b] = od_en ? 1'b0 : val;
      assign uio_oe[b]  = od_en ? (act_oe && !val) : act_oe;
    end
  endgenerate

  // Dedicated outputs P13..P18
  genvar o;
  generate
    for (o = 0; o < 6; o = o + 1) begin : gen_out
      wire [3:0] sel   = pin_cfg[8 + o][3:0];
      wire       inv   = pin_cfg[8 + o][5];
      wire       raw_v = select_src(sel, gpio_out_hi[o], sh_tx_out, tm_out, assist_tx_p, assist_tx_n, lut4_out);
      assign uo_proto_out[o] = (sel == flex_pkg::OUT_HIZ) ? 1'b0 : (raw_v ^ inv);
    end
  endgenerate

  // Readback mux
  always_comb begin
    if (reg_addr <= 5'd13)      reg_rdata = pin_cfg[reg_addr[3:0]];
    else if (reg_addr >= 5'h10 && reg_addr <= 5'h13) reg_rdata = ev_cfg[reg_addr[1:0]];
    else if (reg_addr == 5'h14) reg_rdata = {4'b0, ev_stat};
    else                        reg_rdata = 8'd0;
  end

  integer i;
  always_ff @(posedge clk or negedge rst_n) begin
    if (!rst_n) begin
      sync1     <= 13'h1FFF;
      sync2     <= 13'h1FFF;
      sync_prev <= 13'h1FFF;
      ev_stat   <= 4'd0;
      for (i = 0; i < 14; i = i + 1) begin
        // Default: P0..P7 = GPIO Hi-Z (sel=0, oe=0), P13..P18 = GPIO 0
        pin_cfg[i] <= 8'd0;
      end
      for (i = 0; i < 4; i = i + 1) begin
        ev_cfg[i] <= 8'd0;
      end
    end else if (soft_rst) begin
      ev_stat <= 4'd0;
      for (i = 0; i < 14; i = i + 1) pin_cfg[i] <= 8'd0;
      for (i = 0; i < 4; i = i + 1)  ev_cfg[i]  <= 8'd0;
      sync1     <= raw_in;
      sync2     <= sync1;
      sync_prev <= sync2;
    end else begin
      // 2-FF input sync pipeline
      sync1     <= raw_in;
      sync2     <= sync1;
      sync_prev <= sync2;

      // Update pin edge event latches
      for (i = 0; i < 4; i = i + 1) begin
        logic [3:0] ps;
        logic [1:0] em;
        logic       hit;
        ps = ev_cfg[i][3:0];
        em = ev_cfg[i][5:4];
        hit = 1'b0;
        if (ps <= 4'd12) begin
          if (em == 2'd1)      hit = pin_rise[ps];
          else if (em == 2'd2) hit = pin_fall[ps];
          else if (em == 2'd3) hit = pin_rise[ps] || pin_fall[ps];
        end
        if (hit) ev_stat[i] <= 1'b1;
      end

      // Register writes
      if (reg_we) begin
        if (reg_addr <= 5'd13) begin
          pin_cfg[reg_addr[3:0]] <= reg_wdata;
        end else if (reg_addr >= 5'h10 && reg_addr <= 5'h13) begin
          ev_cfg[reg_addr[1:0]] <= reg_wdata;
        end else if (reg_addr == 5'h14) begin
          ev_stat <= ev_stat & ~reg_wdata[3:0]; // W1C
        end
      end
    end
  end

`ifdef FORMAL
  logic f_past_valid = 1'b0;
  always_ff @(posedge clk) f_past_valid <= 1'b1;
  always_comb if (!f_past_valid) assume(!rst_n);

  genvar fb;
  generate
    for (fb = 0; fb < 8; fb = fb + 1) begin : gen_f_bidir
      always_comb begin
        // Open-drain NEVER drives strong 1
        if (pin_cfg[fb][4]) begin
          assert(uio_out[fb] == 1'b0);
          assert(!(uio_oe[fb] && uio_out[fb]));
        end
        // Hi-Z NEVER enables output driver
        if (pin_cfg[fb][3:0] == flex_pkg::OUT_HIZ) begin
          assert(uio_oe[fb] == 1'b0);
        end
      end
    end
  endgenerate
  // Rising and falling edge detectors are mutually exclusive on all 13 inputs
  always_comb assert((pin_rise & pin_fall) == 13'd0);
`endif
endmodule

`default_nettype wire
