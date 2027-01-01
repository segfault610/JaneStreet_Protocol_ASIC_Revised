/*
 * Copyright (c) 2026 segfault610
 * SPDX-License-Identifier: Apache-2.0
 *
 * PSM-16 Combinational Instruction Decoder & Branch Condition Evaluator.
 * Purely combinational; driven from the registered ir_reg in flex_psm16.
 */
`default_nettype none

module flex_psm16_decode (
    input  wire logic [15:0] ins,
    input  wire logic        flag_z,
    input  wire logic        flag_c,
    input  wire logic        flag_e,
    input  wire logic        flag_m,

    output logic             op_bit0,
    output logic [2:0]       rx_idx,
    output logic [2:0]       ry_idx,
    output logic [7:0]       imm8,
    output logic [9:0]       addr10,
    output logic [3:0]       alu_op,
    output logic [4:0]       sh_op,
    output logic [3:0]       sys_op,

    output logic             is_alu_imm,
    output logic             is_io_imm,
    output logic             is_dmem_op,
    output logic             is_wait_op,
    output logic             is_alu_reg,
    output logic             is_io_ind,
    output logic             is_shift_op,
    output logic             is_jump,
    output logic             is_call,
    output logic             is_ret_sys,
    output logic             cond_met
);
  wire [2:0] top3   = ins[15:13];
  wire [4:0] op5    = ins[15:11];
  wire [2:0] cc_idx = ins[12:10];

  assign op_bit0 = ins[11];
  assign rx_idx = ins[10:8];
  assign ry_idx = ins[7:5];
  assign imm8   = ins[7:0];
  assign addr10 = ins[9:0];
  assign sh_op  = ins[4:0];
  assign sys_op = ins[3:0];

  assign is_alu_imm  = (!ins[15]) && (ins[14:11] <= 4'd9);
  assign is_io_imm   = (op5 == 5'b01010) || (op5 == 5'b01011);
  assign is_dmem_op  = (op5 == 5'b01100) || (op5 == 5'b01101);
  assign is_wait_op  = (op5 == 5'b01110) || (op5 == 5'b01111);
  assign is_alu_reg  = (op5 == 5'b10000);
  assign is_io_ind   = (op5 == 5'b10001);
  assign is_shift_op = (op5 == 5'b10010);
  assign is_jump     = (top3 == 3'b101);
  assign is_call     = (top3 == 3'b110);
  assign is_ret_sys  = (top3 == 3'b111);

  assign alu_op = is_alu_imm ? ins[14:11] : ins[3:0];

  always_comb begin
    case (cc_idx)
      flex_pkg::CC_ALWAYS: cond_met = 1'b1;
      flex_pkg::CC_Z:      cond_met = flag_z;
      flex_pkg::CC_NZ:     cond_met = !flag_z;
      flex_pkg::CC_C:      cond_met = flag_c;
      flex_pkg::CC_NC:     cond_met = !flag_c;
      flex_pkg::CC_E:      cond_met = flag_e;
      flex_pkg::CC_NE:     cond_met = !flag_e;
      flex_pkg::CC_M:      cond_met = flag_m;
      default:             cond_met = 1'b0;
    endcase
  end
endmodule

`default_nettype wire
