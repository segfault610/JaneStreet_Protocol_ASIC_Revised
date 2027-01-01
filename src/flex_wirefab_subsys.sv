/*
 * Copyright (c) 2026 segfault610
 * SPDX-License-Identifier: Apache-2.0
 *
 * Plane 2 — Autonomous 60 MHz WireFabric Datapath Subsystem:
 *   Bundles the 4x Polymorphic Shifters (0x20..0x5F), 4x Dual-Mode Fractional Timers
 *   (0x60..0x9F), Shared Bit-Assist Unit (0xA0..0xBF), and Output-Centric Pin Matrix
 *   (0xE0..0xFF) into a cleanly encapsulated, independently testable subsystem.
 */
`default_nettype none

module flex_wirefab_subsys (
    input  wire logic        clk,
    input  wire logic        rst_n,
    input  wire logic        soft_rst,

    // Unified 8-bit I/O bus (handles 0x20..0xBF and 0xE0..0xFF)
    input  wire logic        io_re,
    input  wire logic        io_we,
    input  wire logic [7:0]  io_addr,
    input  wire logic [7:0]  io_wdata,
    output logic [7:0]       io_rdata,

    // GPIO & WAIT_T auto-clear interfaces from Control Plane
    input  wire logic [7:0]  gpio_out_lo,
    input  wire logic [5:0]  gpio_out_hi,
    input  wire logic [7:0]  gpio_oe_lo,
    input  wire logic [3:0]  tm_clr_pulse,

    // Physical protocol pin pads
    input  wire logic [7:0]  uio_in,
    input  wire logic [4:0]  ui_proto_in,
    output logic [7:0]       uio_out,
    output logic [7:0]       uio_oe,
    output logic [5:0]       uo_proto_out,

    // Status & event flags to Control Plane
    output logic [12:0]      pin_sync,
    output logic [3:0]       pin_ev_flags,
    output logic [3:0]       sh_flag,
    output logic [3:0]       tm_flag,
    output logic             assist_ev
);
  logic [12:0] pin_rise, pin_fall;
  logic [3:0]  tm_out, tm_active, tm_shift_rise, tm_shift_fall;
  logic [3:0]  tm_load_pulse, tm_store_pulse;
  logic [3:0]  sh_tx_out, sh_tx_shift, sh_rx_shift, sh_rx_bit;
  logic [3:0]  sh_lut4_out, sh_buf_loaded;
  logic [3:0]  assist_tx_stall, assist_rx_en;
  logic        assist_rx_bit, assist_rx_valid, assist_tx_p, assist_tx_n;

  // ---- 4x Polymorphic Shifters (0x20..0x5F) ----
  logic [7:0] sh_rdata [0:3];
  genvar gi;
  generate
    for (gi = 0; gi < 4; gi = gi + 1) begin : gen_sh
      wire sh_sel_i = (io_addr[7:4] == (4'h2 + gi[3:0]));
      flex_shifter u_sh (
          .clk             (clk),
          .rst_n           (rst_n),
          .soft_rst        (soft_rst),
          .reg_we          (io_we && sh_sel_i),
          .reg_re          (io_re && sh_sel_i),
          .reg_addr        (io_addr[3:0]),
          .reg_wdata       (io_wdata),
          .reg_rdata       (sh_rdata[gi]),
          .tm_shift_rise   (tm_shift_rise),
          .tm_shift_fall   (tm_shift_fall),
          .tm_load_pulse   (tm_load_pulse),
          .tm_store_pulse  (tm_store_pulse),
          .pin_in          (pin_sync),
          .chain_in        ((gi < 3) ? sh_tx_out[gi + 1] : 1'b1),
          .assist_rx_bit   (assist_rx_bit),
          .assist_rx_valid (assist_rx_valid),
          .assist_rx_en    (assist_rx_en[gi]),
          .assist_tx_stall (assist_tx_stall[gi]),
          .tx_out          (sh_tx_out[gi]),
          .tx_shift_pulse  (sh_tx_shift[gi]),
          .rx_shift_pulse  (sh_rx_shift[gi]),
          .rx_bit_sampled  (sh_rx_bit[gi]),
          .lut4_out        (sh_lut4_out[gi]),
          .buf_loaded      (sh_buf_loaded[gi]),
          .sh_flag         (sh_flag[gi])
      );
    end
  endgenerate

  // ---- 4x Dual-Mode Fractional Timers (0x60..0x9F) ----
  logic [7:0] tm_rdata [0:3];
  generate
    for (gi = 0; gi < 4; gi = gi + 1) begin : gen_tm
      wire tm_sel_i = (io_addr[7:4] == (4'h6 + gi[3:0]));
      flex_timer #(.IDX(gi)) u_tm (
          .clk            (clk),
          .rst_n          (rst_n),
          .soft_rst       (soft_rst),
          .reg_we         (io_we && tm_sel_i),
          .reg_addr       (io_addr[3:0]),
          .reg_wdata      (io_wdata),
          .reg_rdata      (tm_rdata[gi]),
          .pin_in         (pin_sync),
          .pin_rise       (pin_rise),
          .pin_fall       (pin_fall),
          .sh_buf_loaded  (sh_buf_loaded),
          .tm_active_all  (tm_active),
          .wait_clr_pulse (tm_clr_pulse[gi]),
          .tm_out         (tm_out[gi]),
          .tm_active      (tm_active[gi]),
          .tm_shift_rise  (tm_shift_rise[gi]),
          .tm_shift_fall  (tm_shift_fall[gi]),
          .tm_load_pulse  (tm_load_pulse[gi]),
          .tm_store_pulse (tm_store_pulse[gi]),
          .tm_flag        (tm_flag[gi])
      );
    end
  endgenerate

  // ---- Shared Bit-Assist Unit (0xA0..0xBF) ----
  logic [7:0] ba_rdata;
  wire ba_sel = (io_addr[7:5] == 3'b101);
  flex_bitassist u_bitassist (
      .clk             (clk),
      .rst_n           (rst_n),
      .soft_rst        (soft_rst),
      .reg_we          (io_we && ba_sel),
      .reg_addr        (io_addr[4:0]),
      .reg_wdata       (io_wdata),
      .reg_rdata       (ba_rdata),
      .sh_tx_out       (sh_tx_out),
      .sh_tx_shift     (sh_tx_shift),
      .sh_rx_shift     (sh_rx_shift),
      .sh_rx_bit       (sh_rx_bit),
      .tm_shift_rise   (tm_shift_rise),
      .tm_shift_fall   (tm_shift_fall),
      .pin_in          (pin_sync),
      .pin_rise        (pin_rise),
      .pin_fall        (pin_fall),
      .assist_tx_stall (assist_tx_stall),
      .assist_rx_en    (assist_rx_en),
      .assist_rx_bit   (assist_rx_bit),
      .assist_rx_valid (assist_rx_valid),
      .assist_tx_p     (assist_tx_p),
      .assist_tx_n     (assist_tx_n),
      .assist_ev       (assist_ev)
  );

  // ---- Output-Centric Pin Matrix & Sync (0xE0..0xFF) ----
  logic [7:0] pm_rdata;
  wire pm_sel = (io_addr[7:5] == 3'b111);
  flex_pinmux u_pinmux (
      .clk          (clk),
      .rst_n        (rst_n),
      .soft_rst     (soft_rst),
      .reg_we       (io_we && pm_sel),
      .reg_addr     (io_addr[4:0]),
      .reg_wdata    (io_wdata),
      .reg_rdata    (pm_rdata),
      .gpio_out_lo  (gpio_out_lo),
      .gpio_out_hi  (gpio_out_hi),
      .gpio_oe_lo   (gpio_oe_lo),
      .sh_tx_out    (sh_tx_out),
      .tm_out       (tm_out),
      .assist_tx_p  (assist_tx_p),
      .assist_tx_n  (assist_tx_n),
      .lut4_out     (sh_lut4_out),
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

  always_comb begin
    case (io_addr[7:4])
      4'h2:       io_rdata = sh_rdata[0];
      4'h3:       io_rdata = sh_rdata[1];
      4'h4:       io_rdata = sh_rdata[2];
      4'h5:       io_rdata = sh_rdata[3];
      4'h6:       io_rdata = tm_rdata[0];
      4'h7:       io_rdata = tm_rdata[1];
      4'h8:       io_rdata = tm_rdata[2];
      4'h9:       io_rdata = tm_rdata[3];
      4'hA, 4'hB: io_rdata = ba_rdata;
      4'hE, 4'hF: io_rdata = pm_rdata;
      default:    io_rdata = 8'd0;
    endcase
  end
endmodule

`default_nettype wire
