/*
 * Copyright (c) 2026 segfault610
 * SPDX-License-Identifier: Apache-2.0
 *
 * System, GPIO, Global Timer, Scratchpad, and IRQ Control Registers (I/O ports 0x00..0x1F).
 */
`default_nettype none

module flex_sys_regs (
    input  wire logic        clk,
    input  wire logic        rst_n,
    input  wire logic        soft_rst,

    // Register interface (local offset 0x00..0x1F)
    input  wire logic        reg_we,
    input  wire logic        reg_re,
    input  wire logic [4:0]  reg_addr,
    input  wire logic [7:0]  reg_wdata,
    output logic [7:0]       reg_rdata,

    // Status & event inputs
    input  wire logic [7:0]  ev_bank0,
    input  wire logic [7:0]  ev_bank1,
    input  wire logic [7:0]  ev_bank2,
    input  wire logic [3:0]  core_flags,
    input  wire logic [12:0] pin_sync,
    input  wire logic        q1_ne,
    input  wire logic        core_irq_pulse,
    input  wire logic        irq_clr_pulse,

    // GPIO & IRQ outputs
    output logic [7:0]       gpio_out_lo,
    output logic [5:0]       gpio_out_hi,
    output logic [7:0]       gpio_oe_lo,
    output logic             host_irq
);
  logic [23:0] global_timer;
  logic [15:0] global_timer_latch;
  logic [5:0]  gpio_oe_hi;
  logic [7:0]  scratch [0:7];
  logic [2:0]  irq_cfg;
  logic        irq_fw_latch;

  assign host_irq = (irq_cfg[0] && q1_ne)         ||
                    (irq_cfg[1] && core_flags[3]) ||
                    (irq_cfg[2] && irq_fw_latch);

  integer s;
  always_ff @(posedge clk or negedge rst_n) begin
    if (!rst_n) begin
      global_timer       <= 24'd0;
      global_timer_latch <= 16'd0;
      gpio_out_lo        <= 8'd0;
      gpio_oe_lo         <= 8'd0;
      gpio_out_hi        <= 6'd0;
      gpio_oe_hi         <= 6'd0;
      irq_cfg            <= 3'b111;
      irq_fw_latch       <= 1'b0;
      for (s = 0; s < 8; s = s + 1) scratch[s] <= 8'd0;
    end else if (soft_rst) begin
      global_timer       <= 24'd0;
      global_timer_latch <= 16'd0;
      gpio_out_lo        <= 8'd0;
      gpio_oe_lo         <= 8'd0;
      gpio_out_hi        <= 6'd0;
      gpio_oe_hi         <= 6'd0;
      irq_cfg            <= 3'b111;
      irq_fw_latch       <= 1'b0;
      for (s = 0; s < 8; s = s + 1) scratch[s] <= 8'd0;
    end else begin
      global_timer <= global_timer + 24'd1;
      if (core_irq_pulse) irq_fw_latch <= 1'b1;
      if (irq_clr_pulse)  irq_fw_latch <= 1'b0;

      if (reg_re && reg_addr == 5'h04) begin
        global_timer_latch <= global_timer[23:8];
      end

      if (reg_we) begin
        case (reg_addr)
          5'h03: begin
            if (reg_wdata[0]) irq_fw_latch <= 1'b0;
            if (reg_wdata[1]) irq_fw_latch <= 1'b1;
          end
          5'h0A: gpio_out_lo <= reg_wdata;
          5'h0B: gpio_out_hi <= reg_wdata[5:0];
          5'h0C: gpio_oe_lo  <= reg_wdata;
          5'h0D: gpio_oe_hi  <= reg_wdata[5:0];
          5'h0E: gpio_out_lo <= gpio_out_lo | reg_wdata;
          5'h0F: gpio_out_lo <= gpio_out_lo & ~reg_wdata;
          5'h10, 5'h11, 5'h12, 5'h13,
          5'h14, 5'h15, 5'h16, 5'h17: scratch[reg_addr[2:0]] <= reg_wdata;
          5'h18: irq_cfg <= reg_wdata[2:0];
          default: ;
        endcase
      end
    end
  end

  always_comb begin
    case (reg_addr)
      5'h00: reg_rdata = ev_bank0;
      5'h01: reg_rdata = ev_bank1;
      5'h02: reg_rdata = ev_bank2;
      5'h03: reg_rdata = {4'b0, core_flags};
      5'h04: reg_rdata = global_timer[7:0];
      5'h05: reg_rdata = global_timer_latch[7:0];
      5'h06: reg_rdata = global_timer_latch[15:8];
      5'h08: reg_rdata = pin_sync[7:0];
      5'h09: reg_rdata = {3'b0, pin_sync[12:8]};
      5'h0A: reg_rdata = gpio_out_lo;
      5'h0B: reg_rdata = {2'b0, gpio_out_hi};
      5'h0C: reg_rdata = gpio_oe_lo;
      5'h0D: reg_rdata = {2'b0, gpio_oe_hi};
      5'h10, 5'h11, 5'h12, 5'h13,
      5'h14, 5'h15, 5'h16, 5'h17: reg_rdata = scratch[reg_addr[2:0]];
      5'h18: reg_rdata = {5'b0, irq_cfg};
      default: reg_rdata = 8'd0;
    endcase
  end
endmodule

`default_nettype wire
