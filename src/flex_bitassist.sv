/*
 * Copyright (c) 2026 segfault610
 * SPDX-License-Identifier: Apache-2.0
 *
 * Shared Parameterized Bit-Assist Unit (BITASSIST, ports 0xA0..0xBF):
 *   Thin register-mapped shell combining:
 *     - flex_crc_engine : configurable 1..32-bit CRC (4-bit/cycle byte feed + 1-bit auto-tap)
 *     - flex_line_codec : CAN/USB bit-stuffer/destuffer, NRZI, IEEE 802.3 Manchester, USB SE0
 */
`default_nettype none

module flex_bitassist (
    input  wire logic        clk,
    input  wire logic        rst_n,
    input  wire logic        soft_rst,

    // Register interface (local offset 0x00..0x1F = 0xA0..0xBF)
    input  wire logic        reg_we,
    input  wire logic [4:0]  reg_addr,
    input  wire logic [7:0]  reg_wdata,
    output logic [7:0]       reg_rdata,

    // Shifter taps
    input  wire logic [3:0]  sh_tx_out,
    input  wire logic [3:0]  sh_tx_shift,
    input  wire logic [3:0]  sh_rx_shift,
    input  wire logic [3:0]  sh_rx_bit,
    input  wire logic [3:0]  tm_shift_rise,
    input  wire logic [3:0]  tm_shift_fall,

    // Pin inputs for RX codec & USB SE0 detection
    input  wire logic [12:0] pin_in,
    input  wire logic [12:0] pin_rise,
    input  wire logic [12:0] pin_fall,

    // Outputs to Shifters and Pin Matrix
    output logic [3:0]       assist_tx_stall,
    output logic [3:0]       assist_rx_en,
    output logic             assist_rx_bit,
    output logic             assist_rx_valid,
    output logic             assist_tx_p,
    output logic             assist_tx_n,
    output logic             assist_ev
);
  logic [7:0] reg_route;     // [1:0] tx_sh, [2] tx_en, [4:3] rx_sh, [5] rx_en, [7:6] line_mode
  logic [7:0] reg_stuff;     // [2:0] stuff_n, [3] ones_only, [4] force_se0, [5] nrzi_init, [6] manch_pol
  logic [7:0] reg_rx_pin;    // [3:0] pin_p, [7:4] pin_n
  logic [7:0] reg_manch_div;

  wire [1:0] tx_sh     = reg_route[1:0];
  wire       tx_en     = reg_route[2];
  wire [1:0] rx_sh     = reg_route[4:3];
  wire       rx_en     = reg_route[5];
  wire [1:0] line_mode = reg_route[7:6];

  wire [2:0] stuff_n   = reg_stuff[2:0];
  wire       ones_only = reg_stuff[3];
  wire       force_se0 = reg_stuff[4];
  wire       manch_pol = reg_stuff[6];

  wire [3:0] rx_pin_p  = reg_rx_pin[3:0];
  wire [3:0] rx_pin_n  = reg_rx_pin[7:4];
  wire       rx_in_p   = (rx_pin_p <= 4'd12) ? pin_in[rx_pin_p]   : 1'b1;
  wire       rx_in_n   = (rx_pin_n <= 4'd12) ? pin_in[rx_pin_n]   : 1'b0;
  wire       rx_rise_p = (rx_pin_p <= 4'd12) ? pin_rise[rx_pin_p] : 1'b0;
  wire       rx_fall_p = (rx_pin_p <= 4'd12) ? pin_fall[rx_pin_p] : 1'b0;

  wire       codec_rst     = reg_we && (reg_addr == 5'h01) && reg_wdata[7];
  wire       clr_stuff_err = reg_we && (reg_addr == 5'h0F) && reg_wdata[0];
  wire       clr_manch_err = reg_we && (reg_addr == 5'h0F) && reg_wdata[1];
  wire       _unused_tm_fall = |tm_shift_fall;

  // ---- CRC Engine Submodule ----
  logic [7:0]  reg_crc_cfg, reg_crc_ctl;
  logic [31:0] crc_poly, crc_read;
  logic        crc_busy;

  flex_crc_engine u_crc (
      .clk          (clk),
      .rst_n        (rst_n),
      .soft_rst     (soft_rst),
      .reg_we       (reg_we),
      .reg_addr     (reg_addr),
      .reg_wdata    (reg_wdata),
      .tap_tx_en    (tx_en),
      .tap_rx_en    (rx_en),
      .tap_tx_shift (sh_tx_shift[tx_sh]),
      .tap_rx_shift (sh_rx_shift[rx_sh]),
      .tap_tx_bit   (sh_tx_out[tx_sh]),
      .tap_rx_bit   (sh_rx_bit[rx_sh]),
      .reg_crc_cfg  (reg_crc_cfg),
      .reg_crc_ctl  (reg_crc_ctl),
      .crc_poly     (crc_poly),
      .crc_read     (crc_read),
      .crc_busy     (crc_busy)
  );

  // ---- Line Codec & Bit-Stuffer Submodule ----
  logic tx_stuff_active, se0_detect, stuff_err_r, manch_err_r;

  flex_line_codec u_codec (
      .clk             (clk),
      .rst_n           (rst_n),
      .soft_rst        (soft_rst),
      .codec_rst       (codec_rst),
      .nrzi_init_val   (reg_wdata[5]),
      .tx_en           (tx_en),
      .rx_en           (rx_en),
      .line_mode       (line_mode),
      .stuff_n         (stuff_n),
      .ones_only       (ones_only),
      .force_se0       (force_se0),
      .manch_pol       (manch_pol),
      .reg_manch_div   (reg_manch_div),
      .clr_stuff_err   (clr_stuff_err),
      .clr_manch_err   (clr_manch_err),
      .raw_tx_bit      (sh_tx_out[tx_sh]),
      .raw_tx_adv      (sh_tx_shift[tx_sh]),
      .rx_in_p         (rx_in_p),
      .rx_in_n         (rx_in_n),
      .rx_rise_p       (rx_rise_p),
      .rx_fall_p       (rx_fall_p),
      .rx_sample_tick  (tm_shift_rise[rx_sh]),
      .tx_stuff_active (tx_stuff_active),
      .assist_tx_p     (assist_tx_p),
      .assist_tx_n     (assist_tx_n),
      .assist_rx_bit   (assist_rx_bit),
      .assist_rx_valid (assist_rx_valid),
      .se0_detect      (se0_detect),
      .stuff_err_r     (stuff_err_r),
      .manch_err_r     (manch_err_r)
  );

  always_comb begin
    assist_tx_stall = 4'b0000;
    if (tx_en && (stuff_n != 3'd0) && tx_stuff_active) begin
      assist_tx_stall[tx_sh] = 1'b1;
    end
  end

  always_comb begin
    assist_rx_en = 4'b0000;
    if (rx_en && (line_mode == 2'd2 || stuff_n != 3'd0 || line_mode == 2'd1)) begin
      assist_rx_en[rx_sh] = 1'b1;
    end
  end

  assign assist_ev = stuff_err_r || manch_err_r || (rx_en && se0_detect);

  always_comb begin
    case (reg_addr)
      5'h00: reg_rdata = reg_route;
      5'h01: reg_rdata = reg_stuff;
      5'h02: reg_rdata = reg_crc_cfg;
      5'h03: reg_rdata = reg_crc_ctl;
      5'h04: reg_rdata = crc_poly[7:0];
      5'h05: reg_rdata = crc_poly[15:8];
      5'h06: reg_rdata = crc_poly[23:16];
      5'h07: reg_rdata = crc_poly[31:24];
      5'h08: reg_rdata = crc_read[7:0];
      5'h09: reg_rdata = crc_read[15:8];
      5'h0A: reg_rdata = crc_read[23:16];
      5'h0B: reg_rdata = crc_read[31:24];
      5'h0E: reg_rdata = reg_rx_pin;
      5'h0F: reg_rdata = {2'b0, assist_rx_valid, crc_busy, tx_stuff_active, se0_detect, manch_err_r, stuff_err_r};
      5'h10: reg_rdata = reg_manch_div;
      default: reg_rdata = 8'd0;
    endcase
  end

  always_ff @(posedge clk or negedge rst_n) begin
    if (!rst_n) begin
      reg_route     <= 8'd0;
      reg_stuff     <= 8'h20; // nrzi_init=1
      reg_rx_pin    <= 8'd0;
      reg_manch_div <= 8'd3;
    end else if (soft_rst) begin
      reg_route     <= 8'd0;
      reg_stuff     <= 8'h20;
      reg_rx_pin    <= 8'd0;
      reg_manch_div <= 8'd3;
    end else if (reg_we) begin
      case (reg_addr)
        5'h00: reg_route     <= reg_wdata;
        5'h01: reg_stuff     <= {1'b0, reg_wdata[6:0]};
        5'h0E: reg_rx_pin    <= reg_wdata;
        5'h10: reg_manch_div <= reg_wdata;
        default: ;
      endcase
    end
  end
endmodule

`default_nettype wire
