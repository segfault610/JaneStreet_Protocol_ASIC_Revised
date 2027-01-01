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
 *   Key protocol-agnostic hardware primitives:
 *     - Chaining (CTL[6]): enable/disable tracks parent timer (zero-CPU SPI CS_n, I2S LRCLK)
 *     - Pin-Matches-Output Stretch (CTL[4]): pauses when driving 1 on OD pin held low (I2C stretch)
 *     - Single-Edge-Per-Tick Resync (CTL[5]): resyncs phase once per bit on incoming data edge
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
    input  wire logic [3:0]  sh_buf_loaded, // TX shifter has data queued
    input  wire logic [3:0]  tm_active_all, // for timer chaining
    input  wire logic        wait_clr_pulse,// auto-clear TM_FLAG from WAIT_T

    // Outputs to Shifters, Pin Matrix, and Event Bus
    output logic             tm_out,        // timer waveform output (SCK/SCL/CS/PWM)
    output logic             tm_active,     // currently enabled/running
    output logic             tm_shift_rise, // 1-cycle pulse on timer rising edge (bit shift)
    output logic             tm_shift_fall, // 1-cycle pulse on timer falling edge (bit shift)
    output logic             tm_load_pulse, // 1-cycle pulse on start/reload of frame
    output logic             tm_store_pulse,// 1-cycle pulse on completion of frame
    output logic             tm_flag        // event flag (done / tick)
);

  // Configuration registers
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

  wire [3:0] pinsel     = reg_cfg[3:0];
  wire [1:0] edge_mode  = reg_cfg[5:4];
  wire [1:0] trig_src   = reg_cfg[7:6];

  wire [11:0] div12     = {reg_cmp_ext[3:0], reg_cmp_lo};
  wire [2:0]  presc     = reg_cmp_ext[6:4];
  wire        half_st   = reg_cmp_ext[7];

  wire [1:0] trig_sh    = reg_trig[1:0];
  wire [1:0] chain_tm   = reg_trig[3:2];
  wire       idle_out   = reg_trig[4];

  // Live state
  logic        active;
  logic        out_state;     // raw uninverted output level
  logic        flag_r;
  logic        missed_r;
  logic [6:0]  presc_cnt;
  logic [11:0] baud_cnt;
  logic [7:0]  frac_acc;
  logic [7:0]  edge_cnt;
  logic [15:0] dl_cnt;
  logic        resync_armed;  // single-edge-per-tick resync lock

  // Selected pin signals
  logic sel_pin, sel_rise, sel_fall, sel_edge;
  always_comb begin
    if (pinsel <= 4'd12) begin
      sel_pin  = pin_in[pinsel];
      sel_rise = pin_rise[pinsel];
      sel_fall = pin_fall[pinsel];
    end else begin
      sel_pin  = 1'b1;
      sel_rise = 1'b0;
      sel_fall = 1'b0;
    end
    case (edge_mode)
      2'd0: sel_edge = sel_rise;
      2'd1: sel_edge = sel_fall;
      2'd2: sel_edge = sel_rise || sel_fall;
      2'd3: sel_edge = !sel_pin;
    endcase
  end

  // Prescaler tick (1, 2, 4, 8, 16, 32, 64, 128)
  logic [6:0] presc_mask;
  always_comb begin
    case (presc)
      3'd0: presc_mask = 7'd0;
      3'd1: presc_mask = 7'd1;
      3'd2: presc_mask = 7'd3;
      3'd3: presc_mask = 7'd7;
      3'd4: presc_mask = 7'd15;
      3'd5: presc_mask = 7'd31;
      3'd6: presc_mask = 7'd63;
      3'd7: presc_mask = 7'd127;
    endcase
  end
  wire presc_tick = ((presc_cnt & presc_mask) == presc_mask);

  // Trigger evaluation
  logic trig_fire;
  always_comb begin
    case (trig_src)
      2'd0: trig_fire = 1'b0; // software CMD[0] trigger only (or auto-run when started)
      2'd1: trig_fire = sh_buf_loaded[trig_sh];
      2'd2: trig_fire = sel_edge;
      2'd3: trig_fire = tm_active_all[chain_tm];
    endcase
  end

  // I2C clock stretching: pause when driving logical 1 (released OD) while physical pin is still 0
  wire stretch_pause = stretch_en && out_state && !sel_pin;

  // Fractional reload calculation
  wire [8:0]  frac_next    = {1'b0, frac_acc} + {1'b0, reg_frac};
  wire [11:0] baud_reload  = div12 + {11'd0, frac_next[8]};

  // Software command strobes
  wire cmd_we    = reg_we && (reg_addr == 4'h7);
  wire sw_start  = cmd_we && reg_wdata[0];
  wire sw_stop   = cmd_we && reg_wdata[1];
  wire sw_clr    = cmd_we && reg_wdata[2];
  wire stat_we   = reg_we && (reg_addr == 4'h6);

  assign tm_active = active;
  assign tm_flag   = flag_r;
  assign tm_out    = (active ? out_state : idle_out) ^ out_pol;

  // Readback mux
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
      // Default single-cycle pulses
      tm_shift_rise  <= 1'b0;
      tm_shift_fall  <= 1'b0;
      tm_load_pulse  <= 1'b0;
      tm_store_pulse <= 1'b0;

      // Register writes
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

      // Flag clears
      if (wait_clr_pulse || sw_clr || (stat_we && reg_wdata[0])) flag_r   <= 1'b0;
      if (stat_we && reg_wdata[3])                               missed_r <= 1'b0;

      // Mode execution
      if (tmod == 2'd0 || sw_stop) begin
        active    <= 1'b0;
        out_state <= 1'b0;
        presc_cnt <= 7'd0;
      end else if (chain_en && !ext_clk_en) begin
        // CHAIN mode: directly mirrors parent timer active state (e.g. SPI CS_n)
        active    <= tm_active_all[chain_tm];
        out_state <= tm_active_all[chain_tm];
        if (!active && tm_active_all[chain_tm]) tm_load_pulse <= 1'b1;
        if (active && !tm_active_all[chain_tm]) begin
          tm_store_pulse <= 1'b1;
          flag_r         <= 1'b1;
        end
      end else begin
        case (tmod)
          // ------------------------------------------------------------------
          // TMOD=01: DUAL_BAUD_BIT (internal fractional baud OR external pin clock)
          // ------------------------------------------------------------------
          2'd1: begin
            if (!active) begin
              if (sw_start || trig_fire) begin
                active        <= 1'b1;
                out_state     <= half_st;
                presc_cnt     <= 7'd0;
                frac_acc      <= 8'd0;
                // half_start=1 offsets first tick by 1 half-bit (UART RX center sampling)
                baud_cnt      <= div12;
                edge_cnt      <= reg_cmp_hi;
                resync_armed  <= 1'b1;
                tm_load_pulse <= 1'b1;
              end
            end else begin
              if (ext_clk_en) begin
                // External pin clock mode (SPI Slave / I2C Slave):
                // Rising/falling edges of selected pin directly drive shift strobes & edge count!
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
                // Internal fractional baud divider
                if (resync_en && resync_armed && (sel_rise || sel_fall)) begin
                  // One-rule edge-blanked clock recovery (works for UART/CAN NRZ, USB NRZI, & Manchester!):
                  // Snap phase to half-bit center once per bit and align next toggle to sample rise.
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
                      // Half-bit toggle!
                      frac_acc  <= frac_next[7:0];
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

          // ------------------------------------------------------------------
          // TMOD=10: DUAL_PWM (CMP_LO = high ticks, CMP_HI = low ticks)
          // ------------------------------------------------------------------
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

          // ------------------------------------------------------------------
          // TMOD=11: DEADLINE_16 (16-bit periodic / one-shot deadline timer)
          // ------------------------------------------------------------------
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
                  if (flag_r) missed_r <= 1'b1; // previous tick was never cleared!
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
      // 1. One-rule edge-blanked clock recovery invariant:
      //    When resync fires in DUAL_BAUD_BIT, resync_armed clears to 0 (blocking any second
      //    edge such as a mid-bit Manchester transition) and out_state aligns to 0 for sample rise.
      if ($past(tmod) == 2'd1 && !$past(sw_stop) && !$past(chain_en) && !$past(ext_clk_en) &&
          $past(active) && $past(resync_en) && $past(resync_armed) &&
          ($past(sel_rise) || $past(sel_fall))) begin
        assert(!resync_armed);
        assert(!out_state);
        assert(baud_cnt == $past(div12));
      end

      // 2. I2C clock-stretching safety invariant:
      //    While stretch_pause is active (driving released OD=1 while external slave holds pin 0),
      //    baud_cnt and out_state remain frozen (no lost clock edges!).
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
