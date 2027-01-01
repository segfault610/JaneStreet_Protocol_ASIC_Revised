/*
 * Per-Block Unit Testbench: flex_psm16_alu (Folded 3-Group 8-bit ALU)
 * Verifies Logic, Arithmetic (ADD/ADDC/SUB/SUBC/CMP/INC/DEC), and Shift/Unary/BITREV.
 */
`timescale 1ns/1ps
`default_nettype none

module tb_psm16_alu;
  logic [7:0] op_a, op_b;
  logic       flag_c;
  logic [3:0] alu_op;
  logic [4:0] sh_op;
  logic       is_shift_op;

  logic [7:0] logic_res, arith_res, shift_res;
  logic       logic_c, arith_cout, shift_c, shift_upd_c;

  flex_psm16_alu dut (
      .op_a        (op_a),
      .op_b        (op_b),
      .flag_c      (flag_c),
      .alu_op      (alu_op),
      .sh_op       (sh_op),
      .is_shift_op (is_shift_op),
      .logic_res   (logic_res),
      .logic_c     (logic_c),
      .arith_res   (arith_res),
      .arith_cout  (arith_cout),
      .shift_res   (shift_res),
      .shift_c     (shift_c),
      .shift_upd_c (shift_upd_c)
  );

  int errors = 0;

  task automatic chk8(input string name, input logic [7:0] got, input logic [7:0] exp);
    if (got !== exp) begin
      $display("FAIL [%s]: got 0x%02h exp 0x%02h", name, got, exp);
      errors++;
    end
  endtask

  task automatic chk1(input string name, input logic got, input logic exp);
    if (got !== exp) begin
      $display("FAIL [%s]: got %0b exp %0b", name, got, exp);
      errors++;
    end
  endtask

  initial begin
    op_a = 8'd0; op_b = 8'd0; flag_c = 1'b0; alu_op = 4'd0; sh_op = 5'd0; is_shift_op = 1'b0;
    #1;

    // 1. Logic group
    op_a = 8'hA5; op_b = 8'h3C; alu_op = flex_pkg::ALU_AND;  #1; chk8("AND",  logic_res, 8'h24);
    alu_op = flex_pkg::ALU_OR;                                #1; chk8("OR",   logic_res, 8'hBD);
    alu_op = flex_pkg::ALU_XOR;                               #1; chk8("XOR",  logic_res, 8'h99);
    alu_op = flex_pkg::ALU_LOAD;                              #1; chk8("LOAD", logic_res, 8'h3C);
    op_a = 8'h07; op_b = 8'hFF; alu_op = flex_pkg::ALU_TEST;  #1; chk8("TEST", logic_res, 8'h07); chk1("TEST_PARITY", logic_c, 1'b1);

    // 2. Arithmetic group (ADD, ADDC, SUB, SUBC, CMP)
    op_a = 8'hFF; op_b = 8'h02; alu_op = flex_pkg::ALU_ADD;  #1; chk8("ADD",  arith_res, 8'h01); chk1("ADD_C",  arith_cout, 1'b1);
    flag_c = 1'b1;              alu_op = flex_pkg::ALU_ADDC; #1; chk8("ADDC", arith_res, 8'h02); chk1("ADDC_C", arith_cout, 1'b1);
    op_a = 8'h10; op_b = 8'h20; alu_op = flex_pkg::ALU_SUB;  #1; chk8("SUB",  arith_res, 8'hF0); chk1("SUB_B",  arith_cout, 1'b1);
    flag_c = 1'b1;              alu_op = flex_pkg::ALU_SUBC; #1; chk8("SUBC", arith_res, 8'hEF); chk1("SUBC_B", arith_cout, 1'b1);
    op_a = 8'h55; op_b = 8'h55; alu_op = flex_pkg::ALU_CMP;  #1; chk8("CMP",  arith_res, 8'h00); chk1("CMP_B",  arith_cout, 1'b0);

    // 3. Shift / Rotate / Unary / INC / DEC
    is_shift_op = 1'b1;
    op_a = 8'hB4; flag_c = 1'b1;
    sh_op = flex_pkg::SH_SL0;    #1; chk8("SL0",    shift_res, 8'h68); chk1("SL0_C",  shift_c, 1'b1);
    sh_op = flex_pkg::SH_SR0;    #1; chk8("SR0",    shift_res, 8'h5A); chk1("SR0_C",  shift_c, 1'b0);
    sh_op = flex_pkg::SH_RL;     #1; chk8("RL",     shift_res, 8'h69); chk1("RL_C",   shift_c, 1'b1);
    sh_op = flex_pkg::SH_RR;     #1; chk8("RR",     shift_res, 8'h5A); chk1("RR_C",   shift_c, 1'b0);
    sh_op = flex_pkg::SH_SWAP;   #1; chk8("SWAP",   shift_res, 8'h4B); chk1("SWAP_U", shift_upd_c, 1'b0);
    sh_op = flex_pkg::SH_BITREV; #1; chk8("BITREV", shift_res, 8'h2D); chk1("BREV_U", shift_upd_c, 1'b0);
    sh_op = flex_pkg::SH_NOT;    #1; chk8("NOT",    shift_res, 8'h4B);
    op_a = 8'hFF; sh_op = flex_pkg::SH_INC; #1; chk8("INC", shift_res, 8'h00); chk1("INC_C", shift_c, 1'b1);
    op_a = 8'h00; sh_op = flex_pkg::SH_DEC; #1; chk8("DEC", shift_res, 8'hFF); chk1("DEC_B", shift_c, 1'b1);

    if (errors == 0) begin
      $display("PASS: tb_psm16_alu (all logic, arithmetic, shift, and unary ops verified)");
      $finish;
    end else begin
      $display("FAIL: tb_psm16_alu had %0d errors", errors);
      $fatal(1);
    end
  end
endmodule

`default_nettype wire
