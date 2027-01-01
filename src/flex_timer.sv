/*
 * Copyright (c) 2026 segfault610
 * SPDX-License-Identifier: Apache-2.0
 *
 * WireFabric Dual-Mode Fractional Timer (TM0..TM3):
 *   TMOD[1:0]:
 *     00 = OFF
 *     01 = DUAL_BAUD_BIT (12-bit int + 8-bit frac + 3-bit prescaler + 8-bit edge counter)
 *          or EXT_PIN_CLK (when CTL[2]=1: decrements on external pin edges for SPI/I2C Slave)
 *     10 = DUAL_PWM (8-bit high time CMP_LO, 8-bit low time CMP_HI, with prescaler)
 *     11 = DEADLINE_16 (16-bit countdown / periodic tick timer with sticky MISSED flag)
 *
 *   Delegates pin/edge/trigger/prescaler/stretch/fractional math to flex_timer_trig.
 */
`default_nettype none

module flex_timer #(
    parameter int IDX = 0
) (
    input  wire logic        clk,
    input  wire logic        rst_n,
    input  wire logic        soft_rst,

    // Register interface (local offset 0x0..0xF)
    input  wire logic        reg_we,
    input  wire logic [3:0]  reg_addr,
    input  wire logic [7:0]  reg_wdata,
    output logic [7:0]       reg_rdata,

    // External pins & cross-module triggers
    input  wire logic [12:0] pin_in,
    input  wire logic [12:0] pin_rise,
    input  wire logic [12:0] pin_fall,
    input  wire logic [3:0]  sh_buf_loaded,
    input  wire logic [3:0]  tm_active_all,
    input  wire logic        wait_clr_pulse,

    // Outputs to Shifters, Pin Matrix, and Event Bus
    output logic             tm_out,
    output logic             tm_active,
    output logic             tm_shift_rise,
    output logic             tm_shift_fall,
    output logic             tm_load_pulse,
    output logic             tm_store_pulse,
    output logic             tm_flag
);
  logic [7:0] reg_ctl;     // [1:0] TMOD, [2] EXT_CLK, [3] OUT_POL, [4] STRETCH, [5] RESYNC, [6] CHAIN, [7] AUTO_REL
  logic [7:0] reg_cfg;     // [3:0] PINSEL, [5:4] EDGE_MODE, [7:6] TRIG_SRC
  logic [7:0] reg_cmp_lo;  // div[7:0] / pwm_hi / deadline_lo
  logic [7:0] reg_cmp_hi;  // edge_cnt (2*N-1) / pwm_lo / deadline_hi
  logic [7:0] reg_frac;    // 8-bit fractional divider step
  logic [7:0] reg_cmp_ext; // [3:0] div[11:8], [6:4] prescale, [7] half_start
  logic [7:0] reg_trig;    // [1:0] trig_sh, [3:2] chain_tm, [4] idle_out

  wire [1:0] tmod       = reg_ctl[1:0];
  wire       ext_clk_en = reg_ctl[2];
  wire       out_pol    = reg_ctl[3];
  wire       stretch_en = reg_ctl[4];
  wire       resync_en  = reg_ctl[5];
  wire       chain_en   = reg_ctl[6];
  wire       auto_rel   = reg_ctl[7];

  wire [3:0]  pinsel    = reg_cfg[3:0];
  wire [1:0]  edge_mode = reg_cfg[5:4];
  wire [1:0]  trig_src  = reg_cfg[7:6];
  wire [11:0] div12     = {reg_cmp_ext[3:0], reg_cmp_lo};
  wire [2:0]  presc     = reg_cmp_ext[6:4];
  wire        half_st   = reg_cmp_ext[7];
  wire [1:0]  trig_sh   = reg_trig[1:0];
  wire [1:0]  chain_tm  = reg_trig[3:2];
  wire        idle_out  = reg_trig[4];

  logic        active;
  logic        out_state;
  logic        flag_r;
  logic        missed_r;
  logic [6:0]  presc_cnt;
  logic [11:0] baud_cnt;
  logic [7:0]  frac_acc;
  logic [7:0]  edge_cnt;
  logic [15:0] dl_cnt;
  logic        resync_armed;

  // ---- Trigger, Prescaler, Stretch & Fractional Helper Submodule ----
  logic        sel_rise, sel_fall, presc_tick, trig_fire, stretch_pause;
  logic [7:0]  frac_next_lo;
  logic [11:0] baud_reload;

  flex_timer_trig u_trig (
      .pinsel        (pinsel),
      .edge_mode     (edge_mode),
      .trig_src      (trig_src),
      .trig_sh       (trig_sh),
      .chain_tm      (chain_tm),
      .presc         (presc),
      .presc_cnt     (presc_cnt),
      .stretch_en    (stretch_en),
      .out_state     (out_state),
      .div12         (div12),
      .frac_acc      (frac_acc),
      .reg_frac      (reg_frac),
      .pin_in        (pin_in),
      .pin_rise      (pin_rise),
      .pin_fall      (pin_fall),
      .sh_buf_loaded (sh_buf_loaded),
      .tm_active_all (tm_active_all),
      .sel_rise      (sel_rise),
      .sel_fall      (sel_fall),
      .presc_tick    (presc_tick),
      .trig_fire     (trig_fire),
      .stretch_pause (stretch_pause),
      .frac_next_lo  (frac_next_lo),
      .baud_reload   (baud_reload)
  );

  wire cmd_we   = reg_we && (reg_addr == 4'h7);
  wire sw_start = cmd_we && reg_wdata[0];
  wire sw_stop  = cmd_we && reg_wdata[1];
  wire sw_clr   = cmd_we && reg_wdata[2];
  wire stat_we  = reg_we && (reg_addr == 4'h6);

  assign tm_active = active;
  assign tm_flag   = flag_r;
  assign tm_out    = (active ? out_state : idle_out) ^ out_pol;

  always_comb begin
    case (reg_addr)
      4'h0: reg_rdata = reg_ctl;
      4'h1: reg_rdata = reg_cfg;
      4'h2: reg_rdata = reg_cmp_lo;
      4'h3: reg_rdata = reg_cmp_hi;
      4'h4: reg_rdata = reg_frac;
      4'h5: reg_rdata = reg_cmp_ext;
      4'h6: reg_rdata = {4'b0, missed_r, tm_out, active, flag_r};
      4'h8: reg_rdata = reg_trig;
      4'h9: reg_rdata = (tmod == 2'd3) ? dl_cnt[7:0]  : baud_cnt[7:0];
      4'hA: reg_rdata = (tmod == 2'd3) ? dl_cnt[15:8] : edge_cnt;
      default: reg_rdata = 8'd0;
    endcase
  end

  always_ff @(posedge clk or negedge rst_n) begin
    if (!rst_n) begin
      reg_ctl        <= 8'd0;
      reg_cfg        <= 8'd0;
      reg_cmp_lo     <= 8'd0;
      reg_cmp_hi     <= 8'hFF;
      reg_frac       <= 8'd0;
      reg_cmp_ext    <= 8'd0;
      reg_trig       <= {3'd0, 1'b0, 2'((IDX + 3) & 3), 2'(IDX & 3)};
      active         <= 1'b0;
      out_state      <= 1'b0;
      flag_r         <= 1'b0;
      missed_r       <= 1'b0;
      presc_cnt      <= 7'd0;
      baud_cnt       <= 12'd0;
      frac_acc       <= 8'd0;
      edge_cnt       <= 8'd0;
      dl_cnt         <= 16'd0;
      resync_armed   <= 1'b0;
      tm_shift_rise  <= 1'b0;
      tm_shift_fall  <= 1'b0;
      tm_load_pulse  <= 1'b0;
      tm_store_pulse <= 1'b0;
    end else if (soft_rst) begin
      reg_ctl        <= 8'd0;
      reg_cfg        <= 8'd0;
      reg_cmp_lo     <= 8'd0;
      reg_cmp_hi     <= 8'hFF;
      reg_frac       <= 8'd0;
      reg_cmp_ext    <= 8'd0;
      reg_trig       <= {3'd0, 1'b0, 2'((IDX + 3) & 3), 2'(IDX & 3)};
      active         <= 1'b0;
      out_state      <= 1'b0;
      flag_r         <= 1'b0;
      missed_r       <= 1'b0;
      presc_cnt      <= 7'd0;
      baud_cnt       <= 12'd0;
      frac_acc       <= 8'd0;
      edge_cnt       <= 8'd0;
      dl_cnt         <= 16'd0;
      resync_armed   <= 1'b0;
      tm_shift_rise  <= 1'b0;
      tm_shift_fall  <= 1'b0;
      tm_load_pulse  <= 1'b0;
      tm_store_pulse <= 1'b0;
    end else begin
      tm_shift_rise  <= 1'b0;
      tm_shift_fall  <= 1'b0;
      tm_load_pulse  <= 1'b0;
      tm_store_pulse <= 1'b0;

      if (reg_we) begin
        case (reg_addr)
          4'h0: reg_ctl     <= reg_wdata;
          4'h1: reg_cfg     <= reg_wdata;
          4'h2: reg_cmp_lo  <= reg_wdata;
          4'h3: reg_cmp_hi  <= reg_wdata;
          4'h4: reg_frac    <= reg_wdata;
          4'h5: reg_cmp_ext <= reg_wdata;
          4'h8: reg_trig    <= reg_wdata;
          default: ;
        endcase
      end

      if (wait_clr_pulse || sw_clr || (stat_we && reg_wdata[0])) flag_r   <= 1'b0;
      if (stat_we && reg_wdata[3])                               missed_r <= 1'b0;

      if (tmod == 2'd0 || sw_stop) begin
        active    <= 1'b0;
        out_state <= 1'b0;
        presc_cnt <= 7'd0;
      end else if (chain_en && !ext_clk_en) begin
        active    <= tm_active_all[chain_tm];
        out_state <= tm_active_all[chain_tm];
        if (!active && tm_active_all[chain_tm]) tm_load_pulse <= 1'b1;
        if (active && !tm_active_all[chain_tm]) begin
          tm_store_pulse <= 1'b1;
          flag_r         <= 1'b1;
        end
      end else begin
        case (tmod)
          2'd1: begin
            if (!active) begin
              if (sw_start || trig_fire) begin
                active        <= 1'b1;
                out_state     <= half_st;
                presc_cnt     <= 7'd0;
                frac_acc      <= 8'd0;
                baud_cnt      <= div12;
                edge_cnt      <= reg_cmp_hi;
                resync_armed  <= 1'b1;
                tm_load_pulse <= 1'b1;
              end
            end else begin
              if (ext_clk_en) begin
                if (chain_en && !tm_active_all[chain_tm]) begin
                  active <= 1'b0;
                end else if (sel_rise || sel_fall) begin
                  if (sel_rise) begin
                    out_state     <= 1'b1;
                    tm_shift_rise <= 1'b1;
                  end else begin
                    out_state     <= 1'b0;
                    tm_shift_fall <= 1'b1;
                  end
                  if (reg_cmp_hi != 8'hFF) begin
                    if (edge_cnt == 8'd0) begin
                      tm_store_pulse <= 1'b1;
                      flag_r         <= 1'b1;
                      if (auto_rel && (trig_src == 2'd0 || trig_fire)) begin
                        edge_cnt      <= reg_cmp_hi;
                        tm_load_pulse <= 1'b1;
                      end else begin
                        active <= 1'b0;
                      end
                    end else begin
                      edge_cnt <= edge_cnt - 8'd1;
                    end
                  end
                end
              end else begin
                if (resync_en && resync_armed && (sel_rise || sel_fall)) begin
                  baud_cnt     <= div12;
                  presc_cnt    <= 7'd0;
                  out_state    <= 1'b0;
                  resync_armed <= 1'b0;
                end else if (!stretch_pause) begin
                  if (!presc_tick) begin
                    presc_cnt <= presc_cnt + 7'd1;
                  end else begin
                    presc_cnt <= 7'd0;
                    if (baud_cnt == 12'd0) begin
                      frac_acc  <= frac_next_lo;
                      baud_cnt  <= baud_reload;
                      out_state <= !out_state;
                      if (!out_state) begin
                        tm_shift_rise <= 1'b1;
                        resync_armed  <= 1'b1;
                      end else begin
                        tm_shift_fall <= 1'b1;
                      end

                      if (reg_cmp_hi != 8'hFF) begin
                        if (edge_cnt == 8'd0) begin
                          tm_store_pulse <= 1'b1;
                          flag_r         <= 1'b1;
                          if (auto_rel && (trig_src == 2'd0 || trig_fire)) begin
                            edge_cnt      <= reg_cmp_hi;
                            tm_load_pulse <= 1'b1;
                          end else begin
                            active    <= 1'b0;
                            out_state <= 1'b0;
                          end
                        end else begin
                          edge_cnt <= edge_cnt - 8'd1;
                        end
                      end
                    end else begin
                      baud_cnt <= baud_cnt - 12'd1;
                    end
                  end
                end
              end
            end
          end

          2'd2: begin
            if (!active) begin
              if (sw_start || trig_fire || auto_rel) begin
                active    <= 1'b1;
                out_state <= 1'b1;
                presc_cnt <= 7'd0;
                baud_cnt  <= {4'd0, reg_cmp_lo};
              end
            end else begin
              if (!presc_tick) begin
                presc_cnt <= presc_cnt + 7'd1;
              end else begin
                presc_cnt <= 7'd0;
                if (baud_cnt == 12'd0) begin
                  if (out_state) begin
                    out_state     <= 1'b0;
                    baud_cnt      <= {4'd0, reg_cmp_hi};
                    tm_shift_fall <= 1'b1;
                  end else begin
                    out_state     <= 1'b1;
                    baud_cnt      <= {4'd0, reg_cmp_lo};
                    tm_shift_rise <= 1'b1;
                    flag_r        <= 1'b1;
                    if (!auto_rel) begin
                      active    <= 1'b0;
                      out_state <= 1'b0;
                    end
                  end
                end else begin
                  baud_cnt <= baud_cnt - 12'd1;
                end
              end
            end
          end

          2'd3: begin
            if (!active) begin
              if (sw_start || trig_fire) begin
                active    <= 1'b1;
                presc_cnt <= 7'd0;
                dl_cnt    <= {reg_cmp_hi, reg_cmp_lo};
              end
            end else begin
              if (!presc_tick) begin
                presc_cnt <= presc_cnt + 7'd1;
              end else begin
                presc_cnt <= 7'd0;
                if (dl_cnt == 16'd0) begin
                  if (flag_r) missed_r <= 1'b1;
                  flag_r        <= 1'b1;
                  out_state     <= !out_state;
                  tm_shift_rise <= 1'b1;
                  if (auto_rel) begin
                    dl_cnt <= {reg_cmp_hi, reg_cmp_lo};
                  end else begin
                    active <= 1'b0;
                  end
                end else begin
                  dl_cnt <= dl_cnt - 16'd1;
                end
              end
            end
          end

          default: ;
        endcase
      end
    end
  end

`ifdef FORMAL
  logic f_past_valid = 1'b0;
  always_ff @(posedge clk) f_past_valid <= 1'b1;
  always_comb if (!f_past_valid) assume(!rst_n);

  always_ff @(posedge clk) begin
    if (f_past_valid && $past(rst_n) && rst_n && !$past(soft_rst) && !soft_rst) begin
      if ($past(tmod) == 2'd1 && !$past(sw_stop) && !$past(chain_en) && !$past(ext_clk_en) &&
          $past(active) && $past(resync_en) && $past(resync_armed) &&
          ($past(sel_rise) || $past(sel_fall))) begin
        assert(!resync_armed);
        assert(!out_state);
        assert(baud_cnt == $past(div12));
      end

      if ($past(tmod) == 2'd1 && !$past(sw_stop) && !$past(chain_en) && !$past(ext_clk_en) &&
          $past(active) && $past(stretch_pause) &&
          !($past(resync_en) && $past(resync_armed) && ($past(sel_rise) || $past(sel_fall)))) begin
        assert(baud_cnt == $past(baud_cnt));
        assert(out_state == $past(out_state));
      end
    end
  end
`endif
endmodule

`default_nettype wire
