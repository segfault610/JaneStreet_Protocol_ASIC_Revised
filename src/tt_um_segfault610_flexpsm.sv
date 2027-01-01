/*
 * Copyright (c) 2026 segfault610
 * SPDX-License-Identifier: Apache-2.0
 *
 * FlexPSM Top-Level Tiny Tapeout Module (tt_um_segfault610_flexpsm)
 *   - Target: IHP SG13CMOS5L, 8x4 tiles, 60 MHz system clock
 *   - Plane 1: PSM-16 Control Core (flex_psm16) + System/GPIO Regs (flex_sys_regs)
 *   - Plane 2: Autonomous 60 MHz WireFabric Subsystem (flex_wirefab_subsys)
 *   - Memories: 2x RM_IHPSG13_1P_1024x16_c2_bm_bist (u_imem + u_queues.u_dmem)
 *   - Host Interface: Mode 0 SPI Target (flex_host_spi) on ui_in[2:0] / uo_out[1:0]
 */
`default_nettype none

module tt_um_segfault610_flexpsm (
    input  wire [7:0] ui_in,    // [2:0]=Host SPI (sck,cs_n,mosi), [7:3]=P8..P12 proto inputs
    output wire [7:0] uo_out,   // [0]=host_miso, [1]=host_irq, [7:2]=P13..P18 proto outputs
    input  wire [7:0] uio_in,   // P0..P7 bidir inputs
    output wire [7:0] uio_out,  // P0..P7 bidir outputs
    output wire [7:0] uio_oe,   // P0..P7 bidir output enables (1=drive, 0=Hi-Z)
    input  wire       ena,      // always 1 when design is powered
    input  wire       clk,      // 60 MHz system clock
    input  wire       rst_n     // active-low reset
);
  wire _unused_ena = ena;

  // ---- Host SPI & Control Plane Wires ----
  logic        core_run, core_soft_rst, irq_clr_pulse;
  logic        core_halted, core_irq_pulse, dmem_busy;
  logic [9:0]  core_pc;
  logic [3:0]  core_flags;

  logic        host_imem_en, host_imem_we;
  logic [1:0]  host_imem_be;
  logic [9:0]  host_imem_addr;
  logic [15:0] host_imem_wdata;

  logic        host_q_push, host_q_pop, host_raw_req, host_raw_we, host_dmem_ack;
  logic [2:0]  host_q_sel;
  logic [10:0] host_raw_addr;
  logic [7:0]  host_dmem_wdata, host_dmem_rdata;

  logic        dbg_io_we, dbg_io_re;
  logic [7:0]  dbg_io_addr, dbg_io_wdata;
  logic        host_miso, host_irq;

  // ---- IMEM (1024 x 16-bit Foundry SRAM Macro 1: u_imem.u_macro) ----
  logic        psm_imem_en;
  logic [9:0]  psm_imem_addr;
  logic [15:0] imem_rdata;

  wire        imem_en    = core_run ? psm_imem_en   : host_imem_en;
  wire        imem_we    = core_run ? 1'b0          : host_imem_we;
  wire [1:0]  imem_be    = core_run ? 2'b00         : host_imem_be;
  wire [9:0]  imem_addr  = core_run ? psm_imem_addr : host_imem_addr;
  wire [15:0] imem_wdata = host_imem_wdata;

  flex_imem u_imem (
      .clk  (clk),
      .en   (imem_en),
      .we   (imem_we),
      .be   (imem_be),
      .addr (imem_addr),
      .wdata(imem_wdata),
      .rdata(imem_rdata)
  );

  // ---- Unified 256-Port 8-bit I/O Bus ----
  logic       psm_io_re, psm_io_we;
  logic [7:0] psm_io_addr, psm_io_wdata;

  wire        io_re    = core_run ? psm_io_re    : dbg_io_re;
  wire        io_we    = core_run ? psm_io_we    : dbg_io_we;
  wire [7:0]  io_addr  = core_run ? psm_io_addr  : dbg_io_addr;
  wire [7:0]  io_wdata = core_run ? psm_io_wdata : dbg_io_wdata;
  logic [7:0] io_rdata;

  // ---- Inter-Plane Status & Event Signals ----
  logic [12:0] pin_sync;
  logic [3:0]  pin_ev_flags, sh_flag, tm_flag, tm_clr_pulse;
  logic        assist_ev;

  logic        psm_q_ld, psm_q_st, psm_q_inc;
  logic [2:0]  psm_q_sel;
  logic [7:0]  psm_q_wdata, psm_q_rdata;
  logic [7:0]  q_not_empty, q_full;
  logic [7:0]  q_count_0, q_count_1;
  logic [63:0] q_count_flat;
  wire         _unused_q = |{q_full[7:4], q_count_0, q_count_1, dmem_busy};

  wire [7:0] ev_bank0 = {tm_flag, sh_flag};
  wire [7:0] ev_bank1 = {q_not_empty[3:0], pin_ev_flags};
  wire [7:0] ev_bank2 = {q_not_empty[0], assist_ev, tm_flag[1:0], sh_flag};
  wire [7:0] ev_bank3 = {q_not_empty[7:4], q_full[3:0]};

  // ---- System, GPIO & IRQ Registers (0x00..0x1F) ----
  logic [7:0] sys_rdata, gpio_out_lo, gpio_oe_lo;
  logic [5:0] gpio_out_hi;
  wire        sys_sel = (io_addr[7:5] == 3'b000);

  flex_sys_regs u_sys_regs (
      .clk            (clk),
      .rst_n          (rst_n),
      .soft_rst       (core_soft_rst),
      .reg_we         (io_we && sys_sel),
      .reg_re         (io_re && sys_sel),
      .reg_addr       (io_addr[4:0]),
      .reg_wdata      (io_wdata),
      .reg_rdata      (sys_rdata),
      .ev_bank0       (ev_bank0),
      .ev_bank1       (ev_bank1),
      .ev_bank2       (ev_bank2),
      .core_flags     (core_flags),
      .pin_sync       (pin_sync),
      .q1_ne          (q_not_empty[1]),
      .core_irq_pulse (core_irq_pulse),
      .irq_clr_pulse  (irq_clr_pulse),
      .gpio_out_lo    (gpio_out_lo),
      .gpio_out_hi    (gpio_out_hi),
      .gpio_oe_lo     (gpio_oe_lo),
      .host_irq       (host_irq)
  );

  // ---- Plane 1: PSM-16 Control Core ----
  flex_psm16 u_core (
      .clk          (clk),
      .rst_n        (rst_n),
      .soft_rst     (core_soft_rst),
      .run          (core_run),
      .imem_en      (psm_imem_en),
      .imem_addr    (psm_imem_addr),
      .imem_rdata   (imem_rdata),
      .io_re        (psm_io_re),
      .io_we        (psm_io_we),
      .io_addr      (psm_io_addr),
      .io_wdata     (psm_io_wdata),
      .io_rdata     (io_rdata),
      .q_ld         (psm_q_ld),
      .q_st         (psm_q_st),
      .q_auto_inc   (psm_q_inc),
      .q_sel        (psm_q_sel),
      .q_wdata      (psm_q_wdata),
      .q_rdata      (psm_q_rdata),
      .ev_bank0     (ev_bank0),
      .ev_bank1     (ev_bank1),
      .ev_bank2     (ev_bank2),
      .ev_bank3     (ev_bank3),
      .pin_in       (pin_sync),
      .tm_clr_pulse (tm_clr_pulse),
      .pc_out       (core_pc),
      .flags_out    (core_flags),
      .halted_out   (core_halted),
      .irq_pulse    (core_irq_pulse),
      .dmem_busy    (dmem_busy)
  );

  // ---- Plane 2: Autonomous 60 MHz WireFabric Subsystem (0x20..0xBF, 0xE0..0xFF) ----
  logic [7:0] wf_rdata;
  logic [5:0] uo_proto_out;

  flex_wirefab_subsys u_wirefab (
      .clk          (clk),
      .rst_n        (rst_n),
      .soft_rst     (core_soft_rst),
      .io_re        (io_re),
      .io_we        (io_we),
      .io_addr      (io_addr),
      .io_wdata     (io_wdata),
      .io_rdata     (wf_rdata),
      .gpio_out_lo  (gpio_out_lo),
      .gpio_out_hi  (gpio_out_hi),
      .gpio_oe_lo   (gpio_oe_lo),
      .tm_clr_pulse (tm_clr_pulse),
      .uio_in       (uio_in),
      .ui_proto_in  (ui_in[7:3]),
      .uio_out      (uio_out),
      .uio_oe       (uio_oe),
      .uo_proto_out (uo_proto_out),
      .pin_sync     (pin_sync),
      .pin_ev_flags (pin_ev_flags),
      .sh_flag      (sh_flag),
      .tm_flag      (tm_flag),
      .assist_ev    (assist_ev)
  );

  // ---- DMEM Queue Engine (Foundry SRAM Macro 2: u_queues.u_dmem.u_macro, 0xC0..0xDF) ----
  logic [7:0] q_rdata;
  wire        q_sel = (io_addr[7:5] == 3'b110);

  flex_dmem_queues u_queues (
      .clk          (clk),
      .rst_n        (rst_n),
      .soft_rst     (core_soft_rst),
      .psm_ld       (psm_q_ld),
      .psm_st       (psm_q_st),
      .psm_auto_inc (psm_q_inc),
      .psm_qsel     (psm_q_sel),
      .psm_wdata    (psm_q_wdata),
      .psm_rdata    (psm_q_rdata),
      .io_we        (io_we && q_sel),
      .io_addr      (io_addr[4:0]),
      .io_wdata     (io_wdata),
      .io_rdata     (q_rdata),
      .host_q_push  (host_q_push),
      .host_q_pop   (host_q_pop),
      .host_q_sel   (host_q_sel),
      .host_raw_req (host_raw_req),
      .host_raw_we  (host_raw_we),
      .host_raw_addr(host_raw_addr),
      .host_wdata   (host_dmem_wdata),
      .host_ack     (host_dmem_ack),
      .host_rdata   (host_dmem_rdata),
      .q_not_empty  (q_not_empty),
      .q_full       (q_full),
      .q_count_0    (q_count_0),
      .q_count_1    (q_count_1),
      .q_count_flat (q_count_flat)
  );

  // ---- Host SPI Target ----
  flex_host_spi u_host_spi (
      .clk          (clk),
      .rst_n        (rst_n),
      .host_sck     (ui_in[0]),
      .host_cs_n    (ui_in[1]),
      .host_mosi    (ui_in[2]),
      .host_miso    (host_miso),
      .core_run     (core_run),
      .core_soft_rst(core_soft_rst),
      .irq_clr_pulse(irq_clr_pulse),
      .core_halted  (core_halted),
      .core_missed  (core_flags[3]),
      .irq_active   (host_irq),
      .q1_ne        (q_not_empty[1]),
      .q0_full      (q_full[0]),
      .core_pc      (core_pc),
      .q_count_flat (q_count_flat),
      .imem_en      (host_imem_en),
      .imem_we      (host_imem_we),
      .imem_be      (host_imem_be),
      .imem_addr    (host_imem_addr),
      .imem_wdata   (host_imem_wdata),
      .imem_rdata   (imem_rdata),
      .dmem_q_push  (host_q_push),
      .dmem_q_pop   (host_q_pop),
      .dmem_q_sel   (host_q_sel),
      .dmem_raw_req (host_raw_req),
      .dmem_raw_we  (host_raw_we),
      .dmem_raw_addr(host_raw_addr),
      .dmem_wdata   (host_dmem_wdata),
      .dmem_ack     (host_dmem_ack),
      .dmem_rdata   (host_dmem_rdata),
      .dbg_io_we    (dbg_io_we),
      .dbg_io_re    (dbg_io_re),
      .dbg_io_addr  (dbg_io_addr),
      .dbg_io_wdata (dbg_io_wdata),
      .dbg_io_rdata (io_rdata)
  );

  // ---- Top-Level 256-Port I/O Readback Mux ----
  always_comb begin
    case (io_addr[7:5])
      3'b000:  io_rdata = sys_rdata;
      3'b110:  io_rdata = q_rdata;
      default: io_rdata = wf_rdata;
    endcase
  end

  assign uo_out = {uo_proto_out, host_irq, host_miso};
endmodule

`default_nettype wire
