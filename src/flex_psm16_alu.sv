/*
 * Copyright (c) 2026 segfault610
 * SPDX-License-Identifier: Apache-2.0
 *
 * PSM-16 Folded 3-Group 8-bit ALU:
 *   - Group 1: Logic (LOAD, AND, OR, XOR, TEST with odd-parity carry)
 *   - Group 2: Single shared 8-bit adder (ADD, ADDC, SUB, SUBC, CMP, INC, DEC)
 *   - Group 3: Shift / Rotate / Unary (SL*, SR*, RL, RR, SWAP, BITREV, NOT)
 */
`default_nettype none

module flex_psm16_alu (
    input  wire logic [7:0] op_a,
    input  wire logic [7:0] op_b,
    input  wire logic       flag_c,
    input  wire logic [3:0] alu_op,
    input  wire logic [4:0] sh_op,
    input  wire logic       is_shift_op,

    output logic [7:0]      logic_res,
    output logic            logic_c,
    output logic [7:0]      arith_res,
    output logic            arith_cout,
    output logic [7:0]      shift_res,
    output logic            shift_c,
    output logic            shift_upd_c
);
  // Group 1: Logic
  always_comb begin
    logic_c = 1'b0;
    case (alu_op)
      flex_pkg::ALU_LOAD: logic_res = op_b;
      flex_pkg::ALU_AND:  logic_res = op_a & op_b;
      flex_pkg::ALU_OR:   logic_res = op_a | op_b;
      flex_pkg::ALU_XOR:  logic_res = op_a ^ op_b;
      flex_pkg::ALU_TEST: begin
        logic_res = op_a & op_b;
        logic_c   = ^(op_a & op_b);
      end
      default: logic_res = op_b;
    endcase
  end

  // Group 2: Single 8-bit Adder (shared by ADD, ADDC, SUB, SUBC, CMP, INC, DEC)
  logic       arith_sub;
  logic       arith_cin;
  logic [7:0] arith_b_in;
  logic [8:0] arith_sum;

  always_comb begin
    if (is_shift_op && (sh_op == flex_pkg::SH_INC || sh_op == flex_pkg::SH_DEC)) begin
      arith_sub  = (sh_op == flex_pkg::SH_DEC);
      arith_b_in = 8'd1;
      arith_cin  = arith_sub; // 2's complement: a + ~1 + 1
    end else begin
      arith_sub  = (alu_op == flex_pkg::ALU_SUB) || (alu_op == flex_pkg::ALU_SUBC) || (alu_op == flex_pkg::ALU_CMP);
      arith_b_in = op_b;
      if (alu_op == flex_pkg::ALU_ADDC)      arith_cin = flag_c;
      else if (alu_op == flex_pkg::ALU_SUBC) arith_cin = !flag_c;
      else                                   arith_cin = arith_sub;
    end
    arith_sum  = {1'b0, op_a} + {1'b0, arith_sub ? ~arith_b_in : arith_b_in} + {8'd0, arith_cin};
    arith_res  = arith_sum[7:0];
    arith_cout = arith_sub ? !arith_sum[8] : arith_sum[8]; // borrow for SUB/CMP/DEC
  end

  // Group 3: Shift / Rotate / Unary
  always_comb begin
    shift_res   = op_a;
    shift_c     = flag_c;
    shift_upd_c = 1'b1;
    case (sh_op)
      flex_pkg::SH_SL0:    begin shift_res = {op_a[6:0], 1'b0};     shift_c = op_a[7]; end
      flex_pkg::SH_SL1:    begin shift_res = {op_a[6:0], 1'b1};     shift_c = op_a[7]; end
      flex_pkg::SH_SLX:    begin shift_res = {op_a[6:0], op_a[0]};  shift_c = op_a[7]; end
      flex_pkg::SH_SLA:    begin shift_res = {op_a[6:0], flag_c};   shift_c = op_a[7]; end
      flex_pkg::SH_RL:     begin shift_res = {op_a[6:0], op_a[7]};  shift_c = op_a[7]; end
      flex_pkg::SH_SR0:    begin shift_res = {1'b0, op_a[7:1]};     shift_c = op_a[0]; end
      flex_pkg::SH_SR1:    begin shift_res = {1'b1, op_a[7:1]};     shift_c = op_a[0]; end
      flex_pkg::SH_SRX:    begin shift_res = {op_a[7], op_a[7:1]};  shift_c = op_a[0]; end
      flex_pkg::SH_SRA:    begin shift_res = {flag_c, op_a[7:1]};   shift_c = op_a[0]; end
      flex_pkg::SH_RR:     begin shift_res = {op_a[0], op_a[7:1]};  shift_c = op_a[0]; end
      flex_pkg::SH_SWAP:   begin shift_res = {op_a[3:0], op_a[7:4]}; shift_upd_c = 1'b0; end
      flex_pkg::SH_BITREV: begin
        shift_res   = {op_a[0], op_a[1], op_a[2], op_a[3], op_a[4], op_a[5], op_a[6], op_a[7]};
        shift_upd_c = 1'b0;
      end
      flex_pkg::SH_NOT:    begin shift_res = ~op_a; shift_upd_c = 1'b0; end
      flex_pkg::SH_INC:    begin shift_res = arith_res; shift_c = arith_cout; end
      flex_pkg::SH_DEC:    begin shift_res = arith_res; shift_c = arith_cout; end
      default:             begin shift_res = op_a; shift_upd_c = 1'b0; end
    endcase
  end
endmodule

`default_nettype wire
