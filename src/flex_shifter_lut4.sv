/*
 * Copyright (c) 2026 segfault610
 * SPDX-License-Identifier: Apache-2.0
 *
 * Polymorphic LUT4 + 16-bit Masked Pattern Match Helper for flex_shifter.
 * Pure combinational; reuses the shifter's 16-bit SHIFTBUF as a 4-input truth table
 * and MATCH_VAL as four 4-bit pin selectors when is_lut4=1.
 */
`default_nettype none

module flex_shifter_lut4 (
    input  wire logic        is_lut4,
    input  wire logic [12:0] pin_in,
    input  wire logic [15:0] shiftbuf,
    input  wire logic [15:0] rx_next,
    input  wire logic [15:0] match_val,
    input  wire logic [15:0] match_mask,

    output logic             lut4_out,
    output logic             match_hit_comb
);
  function automatic logic pick_lut_in(input logic [3:0] sel, input logic [12:0] p);
    if (sel <= 4'd12) pick_lut_in = p[sel];
    else              pick_lut_in = 1'b0;
  endfunction

  wire [3:0] lut_idx = {
    pick_lut_in(match_val[15:12], pin_in),
    pick_lut_in(match_val[11:8],  pin_in),
    pick_lut_in(match_val[7:4],   pin_in),
    pick_lut_in(match_val[3:0],   pin_in)
  };

  assign lut4_out       = is_lut4 ? shiftbuf[lut_idx] : 1'b0;
  assign match_hit_comb = (((rx_next ^ match_val) & match_mask) == 16'd0);
endmodule

`default_nettype wire
