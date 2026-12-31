/*
 * Copyright (c) 2026 segfault610
 * SPDX-License-Identifier: Apache-2.0
 *
 * Dual Foundry SRAM Wrappers (2x RM_IHPSG13_1P_1024x16_c2_bm_bist):
 *   - flex_imem: 1024 x 16-bit Program SRAM (byte-masked writes for Host SPI)
 *   - flex_dmem: 2048 x 8-bit  Data/Queue SRAM (byte-addressed via A_BM)
 *
 * Define FLEX_GENERIC_SRAM for FPGA (Quartus M10K inference) or fast RTL sim.
 */
`default_nettype none

/* verilator lint_off DECLFILENAME */
module flex_imem (
    input  wire logic        clk,
    input  wire logic        en,
    input  wire logic        we,
    input  wire logic [1:0]  be,      // bit 0 = low byte, bit 1 = high byte
    input  wire logic [9:0]  addr,
    input  wire logic [15:0] wdata,
    output logic [15:0]      rdata
);
`ifdef FORMAL
  (* anyseq *) logic [15:0] f_rdata_imem;
  always_ff @(posedge clk) begin
    if (en && !we) rdata <= f_rdata_imem;
  end
`elsif FLEX_GENERIC_SRAM
  // Separate byte arrays ensure Quartus Lite infers M10K block RAM cleanly.
  logic [7:0] lo [0:1023];
  logic [7:0] hi [0:1023];
  always_ff @(posedge clk) begin
    if (en) begin
      if (we) begin
        if (be[0]) lo[addr] <= wdata[7:0];
      end else begin
        rdata[7:0] <= lo[addr];
      end
    end
  end
  always_ff @(posedge clk) begin
    if (en) begin
      if (we) begin
        if (be[1]) hi[addr] <= wdata[15:8];
      end else begin
        rdata[15:8] <= hi[addr];
      end
    end
  end
`else
  logic [15:0] bm;
  assign bm = {{8{be[1]}}, {8{be[0]}}};
  RM_IHPSG13_1P_1024x16_c2_bm_bist u_macro (
      .A_CLK      (clk),
      .A_MEN      (en),
      .A_WEN      (we),
      .A_REN      (!we),
      .A_ADDR     (addr),
      .A_DIN      (wdata),
      .A_DLY      (1'b1),
      .A_DOUT     (rdata),
      .A_BM       (bm),
      .A_BIST_CLK (1'b0),
      .A_BIST_EN  (1'b0),
      .A_BIST_MEN (1'b0),
      .A_BIST_WEN (1'b0),
      .A_BIST_REN (1'b0),
      .A_BIST_ADDR(10'd0),
      .A_BIST_DIN (16'd0),
      .A_BIST_BM  (16'd0)
  );
`endif
endmodule


module flex_dmem (
    input  wire logic        clk,
    input  wire logic        en,
    input  wire logic        we,
    input  wire logic [10:0] addr,
    input  wire logic [7:0]  wdata,
    output logic [7:0]       rdata
);
`ifdef FORMAL
  (* anyseq *) logic [7:0] f_rdata;
  always_ff @(posedge clk) begin
    if (en && !we) rdata <= f_rdata;
  end
`elsif FLEX_GENERIC_SRAM
  logic [7:0] mem [0:2047];
  always_ff @(posedge clk) begin
    if (en) begin
      if (we) mem[addr] <= wdata;
      else    rdata     <= mem[addr];
    end
  end
`else
  logic        odd_q;
  logic [15:0] word_out;
  always_ff @(posedge clk) begin
    if (en && !we) odd_q <= addr[0];
  end
  assign rdata = odd_q ? word_out[15:8] : word_out[7:0];

  RM_IHPSG13_1P_1024x16_c2_bm_bist u_macro (
      .A_CLK      (clk),
      .A_MEN      (en),
      .A_WEN      (we),
      .A_REN      (!we),
      .A_ADDR     (addr[10:1]),
      .A_DIN      ({wdata, wdata}),
      .A_DLY      (1'b1),
      .A_DOUT     (word_out),
      .A_BM       (addr[0] ? 16'hFF00 : 16'h00FF),
      .A_BIST_CLK (1'b0),
      .A_BIST_EN  (1'b0),
      .A_BIST_MEN (1'b0),
      .A_BIST_WEN (1'b0),
      .A_BIST_REN (1'b0),
      .A_BIST_ADDR(10'd0),
      .A_BIST_DIN (16'd0),
      .A_BIST_BM  (16'd0)
  );
`endif
endmodule
/* verilator lint_on DECLFILENAME */

`default_nettype wire
