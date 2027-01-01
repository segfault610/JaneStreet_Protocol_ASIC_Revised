/*
 * Copyright (c) 2026 segfault610
 * SPDX-License-Identifier: Apache-2.0
 *
 * Configurable 1..32-Bit CRC Engine (shared 4-bit/cycle nibble unit + 1-bit auto-tap).
 * Supports arbitrary polynomials (CRC-5/8/15/16/32), MSB/LSB shift direction,
 * optional XOR-out inversion, and back-to-back 2-cycle byte-feed pitch.
 */
`default_nettype none

module flex_crc_engine (
    input  wire logic        clk,
    input  wire logic        rst_n,
    input  wire logic        soft_rst,

    // Register writes (mapped to Bit-Assist offsets 0x02..0x0D)
    input  wire logic        reg_we,
    input  wire logic [4:0]  reg_addr,
    input  wire logic [7:0]  reg_wdata,

    // Inline auto-tap inputs from selected shifter
    input  wire logic        tap_tx_en,
    input  wire logic        tap_rx_en,
    input  wire logic        tap_tx_shift,
    input  wire logic        tap_rx_shift,
    input  wire logic        tap_tx_bit,
    input  wire logic        tap_rx_bit,

    // Register readbacks & status
    output logic [7:0]       reg_crc_cfg,
    output logic [7:0]       reg_crc_ctl,
    output logic [31:0]      crc_poly,
    output logic [31:0]      crc_read,
    output logic             crc_busy
);
  logic [31:0] crc_state;
  logic [31:0] crc_mask_r;
  logic [31:0] crc_msb_oh_r;
  logic [1:0]  crc_phase;
  logic [7:0]  crc_in_byte;

  wire crc_lsb  = reg_crc_cfg[5];
  wire crc_xout = reg_crc_cfg[6];
  wire crc_auto = reg_crc_cfg[7] || reg_crc_ctl[3];

  function automatic logic [31:0] crc_step1_fast(
      input logic [31:0] st,
      input logic        din,
      input logic [31:0] poly,
      input logic [31:0] msb_oh,
      input logic        lsb_mode
  );
    logic fb;
    if (lsb_mode) begin
      fb = st[0] ^ din;
      crc_step1_fast = {1'b0, st[31:1]} ^ (fb ? poly : 32'd0);
    end else begin
      fb = (|(st & msb_oh)) ^ din;
      crc_step1_fast = {st[30:0], 1'b0} ^ (fb ? poly : 32'd0);
    end
  endfunction

  function automatic logic [31:0] crc_step4_fast(
      input logic [31:0] st,
      input logic [3:0]  nib,
      input logic [31:0] poly,
      input logic [31:0] msb_oh,
      input logic [31:0] mask_v,
      input logic        lsb_mode
  );
    logic [31:0] s;
    s = st;
    if (lsb_mode) begin
      s = crc_step1_fast(s, nib[0], poly, msb_oh, 1'b1);
      s = crc_step1_fast(s, nib[1], poly, msb_oh, 1'b1);
      s = crc_step1_fast(s, nib[2], poly, msb_oh, 1'b1);
      s = crc_step1_fast(s, nib[3], poly, msb_oh, 1'b1);
    end else begin
      s = crc_step1_fast(s, nib[3], poly, msb_oh, 1'b0);
      s = crc_step1_fast(s, nib[2], poly, msb_oh, 1'b0);
      s = crc_step1_fast(s, nib[1], poly, msb_oh, 1'b0);
      s = crc_step1_fast(s, nib[0], poly, msb_oh, 1'b0);
    end
    crc_step4_fast = s & mask_v;
  endfunction

  wire [3:0]  crc_nib_in    = (crc_phase == 2'd2) ? (crc_lsb ? crc_in_byte[3:0] : crc_in_byte[7:4])
                                                  : (crc_lsb ? crc_in_byte[7:4] : crc_in_byte[3:0]);
  wire [31:0] crc_next4     = crc_step4_fast(crc_state, crc_nib_in, crc_poly, crc_msb_oh_r, crc_mask_r, crc_lsb);

  wire        tap_tx_strobe = crc_auto && !reg_crc_ctl[0] && tap_tx_en && tap_tx_shift;
  wire        tap_rx_strobe = crc_auto &&  reg_crc_ctl[0] && tap_rx_en && tap_rx_shift;
  wire        tap_bit       = reg_crc_ctl[0] ? tap_rx_bit : tap_tx_bit;
  wire        crc_bit_in    = (reg_we && reg_addr == 5'h0D) ? reg_wdata[0] : tap_bit;
  wire [31:0] crc_next1     = crc_step1_fast(crc_state, crc_bit_in, crc_poly, crc_msb_oh_r, crc_lsb) & crc_mask_r;

  assign crc_read = crc_xout ? ((~crc_state) & crc_mask_r) : (crc_state & crc_mask_r);
  assign crc_busy = (crc_phase != 2'd0);

  always_ff @(posedge clk or negedge rst_n) begin
    if (!rst_n) begin
      reg_crc_cfg  <= 8'd0;
      reg_crc_ctl  <= 8'd0;
      crc_poly     <= 32'hEDB8_8320;
      crc_state    <= 32'hFFFF_FFFF;
      crc_mask_r   <= 32'hFFFF_FFFF;
      crc_msb_oh_r <= 32'h8000_0000;
      crc_phase    <= 2'd0;
      crc_in_byte  <= 8'd0;
    end else if (soft_rst) begin
      reg_crc_cfg  <= 8'd0;
      reg_crc_ctl  <= 8'd0;
      crc_poly     <= 32'hEDB8_8320;
      crc_state    <= 32'hFFFF_FFFF;
      crc_mask_r   <= 32'hFFFF_FFFF;
      crc_msb_oh_r <= 32'h8000_0000;
      crc_phase    <= 2'd0;
      crc_in_byte  <= 8'd0;
    end else begin
      if (crc_phase != 2'd0) begin
        crc_state <= crc_next4;
        crc_phase <= crc_phase - 2'd1;
      end else if (tap_tx_strobe || tap_rx_strobe) begin
        crc_state <= crc_next1;
      end

      if (reg_we) begin
        case (reg_addr)
          5'h02: begin
            reg_crc_cfg  <= reg_wdata;
            crc_msb_oh_r <= 32'd1 << reg_wdata[4:0];
            crc_mask_r   <= (reg_wdata[4:0] == 5'd31) ? 32'hFFFF_FFFF : ((32'd1 << (reg_wdata[4:0] + 5'd1)) - 32'd1);
          end
          5'h03: begin
            reg_crc_ctl <= reg_wdata;
            if (reg_wdata[1]) crc_state <= crc_mask_r;
            if (reg_wdata[2]) crc_state <= 32'd0;
          end
          5'h04: crc_poly[7:0]   <= reg_wdata;
          5'h05: crc_poly[15:8]  <= reg_wdata;
          5'h06: crc_poly[23:16] <= reg_wdata;
          5'h07: crc_poly[31:24] <= reg_wdata;
          5'h08: crc_state[7:0]  <= reg_wdata;
          5'h09: crc_state[15:8] <= reg_wdata;
          5'h0A: crc_state[23:16]<= reg_wdata;
          5'h0B: crc_state[31:24]<= reg_wdata;
          5'h0C: begin
            crc_in_byte <= reg_wdata;
            crc_phase   <= 2'd2;
          end
          5'h0D: crc_state       <= crc_next1;
          default: ;
        endcase
      end
    end
  end
endmodule

`default_nettype wire
