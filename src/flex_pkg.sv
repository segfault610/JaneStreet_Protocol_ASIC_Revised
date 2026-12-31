/*
 * Copyright (c) 2026 segfault610
 * SPDX-License-Identifier: Apache-2.0
 *
 * FlexPSM Architectural Package — Single Source of Truth for ISA & 256-Port I/O Map.
 */
`default_nettype none

/* verilator lint_off UNUSEDPARAM */
package flex_pkg;

  // --- ALU Operation Codes (4-bit) ---
  localparam logic [3:0] ALU_LOAD = 4'd0;
  localparam logic [3:0] ALU_AND  = 4'd1;
  localparam logic [3:0] ALU_OR   = 4'd2;
  localparam logic [3:0] ALU_XOR  = 4'd3;
  localparam logic [3:0] ALU_TEST = 4'd4;
  localparam logic [3:0] ALU_ADD  = 4'd5;
  localparam logic [3:0] ALU_ADDC = 4'd6;
  localparam logic [3:0] ALU_SUB  = 4'd7;
  localparam logic [3:0] ALU_SUBC = 4'd8;
  localparam logic [3:0] ALU_CMP  = 4'd9;

  // --- Shift / Unary Operation Codes (5-bit) ---
  localparam logic [4:0] SH_SL0    = 5'd0;
  localparam logic [4:0] SH_SL1    = 5'd1;
  localparam logic [4:0] SH_SLX    = 5'd2;
  localparam logic [4:0] SH_SLA    = 5'd3;
  localparam logic [4:0] SH_RL     = 5'd4;
  localparam logic [4:0] SH_SR0    = 5'd5;
  localparam logic [4:0] SH_SR1    = 5'd6;
  localparam logic [4:0] SH_SRX    = 5'd7;
  localparam logic [4:0] SH_SRA    = 5'd8;
  localparam logic [4:0] SH_RR     = 5'd9;
  localparam logic [4:0] SH_SWAP   = 5'd10;
  localparam logic [4:0] SH_BITREV = 5'd11;
  localparam logic [4:0] SH_NOT    = 5'd12;
  localparam logic [4:0] SH_INC    = 5'd13;
  localparam logic [4:0] SH_DEC    = 5'd14;

  // --- Condition Codes (3-bit) ---
  localparam logic [2:0] CC_ALWAYS = 3'd0;
  localparam logic [2:0] CC_Z      = 3'd1;
  localparam logic [2:0] CC_NZ     = 3'd2;
  localparam logic [2:0] CC_C      = 3'd3;
  localparam logic [2:0] CC_NC     = 3'd4;
  localparam logic [2:0] CC_E      = 3'd5;
  localparam logic [2:0] CC_NE     = 3'd6;
  localparam logic [2:0] CC_M      = 3'd7;

  // --- RET / SYS Sub-opcodes (4-bit) ---
  localparam logic [3:0] SYS_RET     = 4'd0;
  localparam logic [3:0] SYS_NOP     = 4'd1;
  localparam logic [3:0] SYS_CLR_M   = 4'd2;
  localparam logic [3:0] SYS_SET_IRQ = 4'd3;
  localparam logic [3:0] SYS_HALT    = 4'd4;
  localparam logic [3:0] SYS_SET_E   = 4'd5;
  localparam logic [3:0] SYS_CLR_E   = 4'd6;
  localparam logic [3:0] SYS_CLR_C   = 4'd7;
  localparam logic [3:0] SYS_SET_C   = 4'd8;

  // --- Pin Matrix OUT_SEL Constants ---
  localparam logic [3:0] OUT_GPIO     = 4'd0;
  localparam logic [3:0] OUT_SH0      = 4'd1;
  localparam logic [3:0] OUT_SH1      = 4'd2;
  localparam logic [3:0] OUT_SH2      = 4'd3;
  localparam logic [3:0] OUT_SH3      = 4'd4;
  localparam logic [3:0] OUT_TM0      = 4'd5;
  localparam logic [3:0] OUT_TM1      = 4'd6;
  localparam logic [3:0] OUT_TM2      = 4'd7;
  localparam logic [3:0] OUT_TM3      = 4'd8;
  localparam logic [3:0] OUT_ASSIST_P = 4'd9;
  localparam logic [3:0] OUT_ASSIST_N = 4'd10;
  localparam logic [3:0] OUT_LUT0     = 4'd11;
  localparam logic [3:0] OUT_LUT1     = 4'd12;
  localparam logic [3:0] OUT_LUT2     = 4'd13;
  localparam logic [3:0] OUT_LUT3     = 4'd14;
  localparam logic [3:0] OUT_HIZ      = 4'd15;

  // --- Host SPI Command Opcodes ---
  localparam logic [7:0] CMD_GET_ID       = 8'h00;
  localparam logic [7:0] CMD_GET_STATUS   = 8'h01;
  localparam logic [7:0] CMD_SET_CTRL     = 8'h02;
  localparam logic [7:0] CMD_WRITE_IMEM   = 8'h10;
  localparam logic [7:0] CMD_READ_IMEM    = 8'h11;
  localparam logic [7:0] CMD_PUSH_Q_BASE  = 8'h20; // 0x20..0x27
  localparam logic [7:0] CMD_POP_Q_BASE   = 8'h30; // 0x30..0x37
  localparam logic [7:0] CMD_GET_QCOUNTS  = 8'h40;
  localparam logic [7:0] CMD_WRITE_DMEM   = 8'h50;
  localparam logic [7:0] CMD_READ_DMEM    = 8'h51;
  localparam logic [7:0] CMD_WRITE_IO     = 8'h60;
  localparam logic [7:0] CMD_READ_IO      = 8'h61;

endpackage
/* verilator lint_on UNUSEDPARAM */

`default_nettype wire
