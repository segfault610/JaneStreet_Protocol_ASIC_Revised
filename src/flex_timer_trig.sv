/*
 * Copyright (c) 2026 segfault610
 * SPDX-License-Identifier: Apache-2.0
 *
 * Combinational Trigger, Prescaler, Pin-Edge, Stretch, and Fractional Baud Helper
 * for flex_timer. Keeps the timer state machine clean and easy to inspect.
 */
`default_nettype none

module flex_timer_trig (
    input  wire logic [3:0]  pinsel,
    input  wire logic [1:0]  edge_mode,
    input  wire logic [1:0]  trig_src,
    input  wire logic [1:0]  trig_sh,
    input  wire logic [1:0]  chain_tm,
    input  wire logic [2:0]  presc,
    input  wire logic [6:0]  presc_cnt,
    input  wire logic        stretch_en,
    input  wire logic        out_state,
    input  wire logic [11:0] div12,
    input  wire logic [7:0]  frac_acc,
    input  wire logic [7:0]  reg_frac,

    input  wire logic [12:0] pin_in,
    input  wire logic [12:0] pin_rise,
    input  wire logic [12:0] pin_fall,
    input  wire logic [3:0]  sh_buf_loaded,
    input  wire logic [3:0]  tm_active_all,

    output logic             sel_rise,
    output logic             sel_fall,
    output logic             presc_tick,
    output logic             trig_fire,
    output logic             stretch_pause,
    output logic [7:0]       frac_next_lo,
    output logic [11:0]      baud_reload
);
  logic sel_pin, sel_edge;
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
  assign presc_tick = ((presc_cnt & presc_mask) == presc_mask);

  always_comb begin
    case (trig_src)
      2'd0: trig_fire = 1'b0;
      2'd1: trig_fire = sh_buf_loaded[trig_sh];
      2'd2: trig_fire = sel_edge;
      2'd3: trig_fire = tm_active_all[chain_tm];
    endcase
  end

  assign stretch_pause = stretch_en && out_state && !sel_pin;

  wire [8:0] frac_sum = {1'b0, frac_acc} + {1'b0, reg_frac};
  assign frac_next_lo = frac_sum[7:0];
  assign baud_reload  = div12 + {11'd0, frac_sum[8]};
endmodule

`default_nettype wire
