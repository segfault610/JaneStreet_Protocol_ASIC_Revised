/*
 * Copyright (c) 2026 segfault610
 * SPDX-License-Identifier: Apache-2.0
 *
 * Wire-Speed Bit-Stuffer / Destuffer + Line Codec (Bypass, NRZI, Manchester, Diff/SE0).
 * Supports CAN (N=5 both-polarity) and USB (N=6 ones-only) bit-stuffing, IEEE 802.3
 * 10BASE-T Manchester encoding/decoding, and differential USB SE0 force/detect.
 */
`default_nettype none

module flex_line_codec (
    input  wire logic        clk,
    input  wire logic        rst_n,
    input  wire logic        soft_rst,
    input  wire logic        codec_rst,
    input  wire logic        nrzi_init_val,

    // Configuration
    input  wire logic        tx_en,
    input  wire logic        rx_en,
    input  wire logic [1:0]  line_mode,     // 0=Bypass, 1=NRZI, 2=Manchester, 3=Diff
    input  wire logic [2:0]  stuff_n,
    input  wire logic        ones_only,
    input  wire logic        force_se0,
    input  wire logic        manch_pol,
    input  wire logic [7:0]  reg_manch_div,

    // Error clear pulses
    input  wire logic        clr_stuff_err,
    input  wire logic        clr_manch_err,

    // TX shifter tap
    input  wire logic        raw_tx_bit,
    input  wire logic        raw_tx_adv,

    // RX pin & sample tick inputs
    input  wire logic        rx_in_p,
    input  wire logic        rx_in_n,
    input  wire logic        rx_rise_p,
    input  wire logic        rx_fall_p,
    input  wire logic        rx_sample_tick,

    // Outputs
    output logic             tx_stuff_active,
    output logic             assist_tx_p,
    output logic             assist_tx_n,
    output logic             assist_rx_bit,
    output logic             assist_rx_valid,
    output logic             se0_detect,
    output logic             stuff_err_r,
    output logic             manch_err_r
);
  logic [2:0] tx_run_cnt;
  logic       tx_last_bit;
  logic       tx_nrzi_level;
  logic       tx_cur_data;
  logic       tx_manch_half;
  logic [7:0] tx_manch_cnt;

  logic       rx_nrzi_prev;
  logic [2:0] rx_run_cnt;
  logic       rx_last_bit;
  logic       rx_drop_next;
  logic [7:0] rx_manch_cnt;

  wire rx_edge_p = rx_rise_p || rx_fall_p;
  assign se0_detect = !rx_in_p && !rx_in_n;

  logic coded_tx_bit;
  always_comb begin
    case (line_mode)
      2'd0: coded_tx_bit = tx_cur_data;
      2'd1: coded_tx_bit = tx_nrzi_level;
      2'd2: coded_tx_bit = tx_cur_data ^ tx_manch_half ^ manch_pol;
      2'd3: coded_tx_bit = tx_cur_data;
    endcase
  end

  assign assist_tx_p = force_se0 ? 1'b0 : coded_tx_bit;
  assign assist_tx_n = force_se0 ? 1'b0 : !coded_tx_bit;

  always_ff @(posedge clk or negedge rst_n) begin
    if (!rst_n) begin
      tx_run_cnt      <= 3'd0;
      tx_last_bit     <= 1'b1;
      tx_stuff_active <= 1'b0;
      tx_nrzi_level   <= 1'b1;
      tx_cur_data     <= 1'b1;
      tx_manch_half   <= 1'b0;
      tx_manch_cnt    <= 8'd0;
      rx_nrzi_prev    <= 1'b1;
      rx_run_cnt      <= 3'd0;
      rx_last_bit     <= 1'b1;
      rx_drop_next    <= 1'b0;
      rx_manch_cnt    <= 8'd0;
      stuff_err_r     <= 1'b0;
      manch_err_r     <= 1'b0;
      assist_rx_bit   <= 1'b0;
      assist_rx_valid <= 1'b0;
    end else if (soft_rst) begin
      tx_run_cnt      <= 3'd0;
      tx_last_bit     <= 1'b1;
      tx_stuff_active <= 1'b0;
      tx_nrzi_level   <= 1'b1;
      tx_cur_data     <= 1'b1;
      tx_manch_half   <= 1'b0;
      tx_manch_cnt    <= 8'd0;
      rx_nrzi_prev    <= 1'b1;
      rx_run_cnt      <= 3'd0;
      rx_last_bit     <= 1'b1;
      rx_drop_next    <= 1'b0;
      rx_manch_cnt    <= 8'd0;
      stuff_err_r     <= 1'b0;
      manch_err_r     <= 1'b0;
      assist_rx_bit   <= 1'b0;
      assist_rx_valid <= 1'b0;
    end else begin
      assist_rx_valid <= 1'b0;
      if (clr_stuff_err) stuff_err_r <= 1'b0;
      if (clr_manch_err) manch_err_r <= 1'b0;

      if (codec_rst) begin
        tx_run_cnt      <= 3'd0;
        tx_last_bit     <= 1'b1;
        tx_stuff_active <= 1'b0;
        tx_nrzi_level   <= nrzi_init_val;
        tx_cur_data     <= 1'b1;
        tx_manch_half   <= 1'b0;
        tx_manch_cnt    <= 8'd0;
        rx_nrzi_prev    <= nrzi_init_val;
        rx_run_cnt      <= 3'd0;
        rx_last_bit     <= 1'b1;
        rx_drop_next    <= 1'b0;
        rx_manch_cnt    <= 8'd0;
        stuff_err_r     <= 1'b0;
        manch_err_r     <= 1'b0;
      end else begin
        // ---- TX Path: Bit-Stuffer + NRZI + Manchester ----
        if (tx_en) begin
          if (line_mode == 2'd2) begin
            if (raw_tx_adv) begin
              tx_cur_data   <= raw_tx_bit;
              tx_manch_half <= 1'b0;
              tx_manch_cnt  <= (reg_manch_div > 8'd1) ? (reg_manch_div - 8'd1) : 8'd0;
            end else if (tx_manch_cnt != 8'd0) begin
              tx_manch_cnt <= tx_manch_cnt - 8'd1;
            end else if (!tx_manch_half) begin
              tx_manch_half <= 1'b1;
            end
          end else if (raw_tx_adv) begin
            if (tx_stuff_active) begin
              logic stuff_bit;
              stuff_bit       = ones_only ? 1'b0 : !tx_last_bit;
              tx_cur_data     <= stuff_bit;
              tx_last_bit     <= stuff_bit;
              tx_run_cnt      <= ones_only ? 3'd0 : 3'd1;
              tx_stuff_active <= 1'b0;
              if (line_mode == 2'd1 && !stuff_bit) tx_nrzi_level <= !tx_nrzi_level;
            end else begin
              tx_cur_data <= raw_tx_bit;
              if (line_mode == 2'd1 && !raw_tx_bit) tx_nrzi_level <= !tx_nrzi_level;

              if (stuff_n != 3'd0) begin
                if (ones_only) begin
                  if (raw_tx_bit) begin
                    if (tx_run_cnt + 3'd1 >= stuff_n) begin
                      tx_stuff_active <= 1'b1;
                      tx_run_cnt      <= 3'd0;
                    end else begin
                      tx_run_cnt <= tx_run_cnt + 3'd1;
                    end
                  end else begin
                    tx_run_cnt <= 3'd0;
                  end
                end else begin
                  if (raw_tx_bit == tx_last_bit) begin
                    if (tx_run_cnt + 3'd1 >= stuff_n) begin
                      tx_stuff_active <= 1'b1;
                      tx_run_cnt      <= 3'd0;
                    end else begin
                      tx_run_cnt <= tx_run_cnt + 3'd1;
                    end
                  end else begin
                    tx_run_cnt <= 3'd1;
                  end
                end
                tx_last_bit <= raw_tx_bit;
              end
            end
          end
        end

        // ---- RX Path: Manchester / NRZI + Bit-Destuffer ----
        if (rx_en) begin
          if (line_mode == 2'd2) begin
            if (rx_manch_cnt != 8'd0) begin
              rx_manch_cnt <= rx_manch_cnt - 8'd1;
            end else if (rx_edge_p) begin
              assist_rx_bit   <= rx_rise_p ^ manch_pol;
              assist_rx_valid <= 1'b1;
              rx_manch_cnt    <= reg_manch_div + {1'b0, reg_manch_div[7:1]};
            end
          end else if (rx_sample_tick) begin
            logic dec_bit;
            if (line_mode == 2'd1) begin
              dec_bit      = (rx_in_p == rx_nrzi_prev);
              rx_nrzi_prev <= rx_in_p;
            end else begin
              dec_bit = rx_in_p;
            end

            if (stuff_n != 3'd0) begin
              if (rx_drop_next) begin
                logic exp_stuff;
                exp_stuff = ones_only ? 1'b0 : !rx_last_bit;
                if (dec_bit != exp_stuff) stuff_err_r <= 1'b1;
                rx_drop_next <= 1'b0;
                rx_run_cnt   <= ones_only ? 3'd0 : 3'd1;
                rx_last_bit  <= dec_bit;
              end else begin
                assist_rx_bit   <= dec_bit;
                assist_rx_valid <= 1'b1;
                if (ones_only) begin
                  if (dec_bit) begin
                    if (rx_run_cnt + 3'd1 >= stuff_n) begin
                      rx_drop_next <= 1'b1;
                      rx_run_cnt   <= 3'd0;
                    end else begin
                      rx_run_cnt <= rx_run_cnt + 3'd1;
                    end
                  end else begin
                    rx_run_cnt <= 3'd0;
                  end
                end else begin
                  if (dec_bit == rx_last_bit) begin
                    if (rx_run_cnt + 3'd1 >= stuff_n) begin
                      rx_drop_next <= 1'b1;
                      rx_run_cnt   <= 3'd0;
                    end else begin
                      rx_run_cnt <= rx_run_cnt + 3'd1;
                    end
                  end else begin
                    rx_run_cnt <= 3'd1;
                  end
                end
                rx_last_bit <= dec_bit;
              end
            end else begin
              assist_rx_bit   <= dec_bit;
              assist_rx_valid <= 1'b1;
            end
          end
        end
      end
    end
  end
endmodule

`default_nettype wire
