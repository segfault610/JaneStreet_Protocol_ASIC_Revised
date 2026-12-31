/*
 * Copyright (c) 2026 segfault610
 * SPDX-License-Identifier: Apache-2.0
 *
 * FlexPSM Top-Level Tiny Tapeout Module (tt_um_segfault610_flexpsm)
 *   - Target: IHP SG13CMOS5L, 8x4 tiles, 60 MHz system clock
 *   - Plane 1: PSM-16 Control Core (strictly 2-cycle T-state, 30 MIPS)
 *   - Plane 2: Autonomous 60 MHz WireFabric Fabric (4x Shifters, 4x Timers, Bit-Assist, Pin Matrix)
 *   - Memories: 2x RM_IHPSG13_1P_1024x16_c2_bm_bist (1024x16 IMEM + 2048x8 DMEM Queues)
 *   - Host Interface: Mode 0 SPI Target on ui_in[2:0] / uo_out[1:0]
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

  // ---- Host SPI & Control Signals ----
  logic        core_run;
  logic        core_soft_rst;
  logic        irq_clr_pulse;
  logic        core_halted;
  logic        core_irq_pulse;
  logic [9:0]  core_pc;
  logic [3:0]  core_flags; // {M, E, C, Z}
  logic        dmem_busy;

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

  logic        host_miso;
  logic        host_irq;

  // ---- IMEM (1024 x 16-bit Macro 1) ----
  logic        psm_imem_en;
  logic [9:0]  psm_imem_addr;
  logic [15:0] imem_rdata;

  wire        imem_en    = core_run ? psm_imem_en : host_imem_en;
  wire        imem_we    = core_run ? 1'b0        : host_imem_we;
  wire [1:0]  imem_be    = core_run ? 2'b00       : host_imem_be;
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

  wire       io_re    = core_run ? psm_io_re    : dbg_io_re;
  wire       io_we    = core_run ? psm_io_we    : dbg_io_we;
  wire [7:0] io_addr  = core_run ? psm_io_addr  : dbg_io_addr;
  wire [7:0] io_wdata = core_run ? psm_io_wdata : dbg_io_wdata;
  logic [7:0] io_rdata;

  // ---- Inter-block Wires ----
  logic [12:0] pin_sync, pin_rise, pin_fall;
  logic [3:0]  pin_ev_flags;

  logic [3:0]  tm_out, tm_active, tm_shift_rise, tm_shift_fall;
  logic [3:0]  tm_load_pulse, tm_store_pulse, tm_flag, tm_clr_pulse;

  logic [3:0]  sh_tx_out, sh_tx_shift, sh_rx_shift, sh_rx_bit;
  logic [3:0]  sh_lut4_out, sh_buf_loaded, sh_flag;

  logic [3:0]  assist_tx_stall, assist_rx_en;
  logic        assist_rx_bit, assist_rx_valid, assist_tx_p, assist_tx_n, assist_ev;

  logic        psm_q_ld, psm_q_st, psm_q_inc;
  logic [2:0]  psm_q_sel;
  logic [7:0]  psm_q_wdata, psm_q_rdata;
  logic [7:0]  q_not_empty, q_full;
  logic [7:0]  q_count_0, q_count_1;
  logic [63:0] q_count_flat;
  wire         _unused_q = |{q_full[7:4], q_count_0, q_count_1};

  // Event banks
  wire [7:0] ev_bank0 = {tm_flag, sh_flag};
  wire [7:0] ev_bank1 = {q_not_empty[3:0], pin_ev_flags};
  wire [7:0] ev_bank2 = {q_not_empty[0], assist_ev, tm_flag[1:0], sh_flag};
  wire [7:0] ev_bank3 = {q_not_empty[7:4], q_full[3:0]};

  // ---- SYS & GPIO Registers (0x00..0x1F) ----
  logic [23:0] global_timer;
  logic [15:0] global_timer_latch;
  logic [7:0]  gpio_out_lo, gpio_oe_lo;
  logic [5:0]  gpio_out_hi, gpio_oe_hi;
  logic [7:0]  scratch [0:7];
  logic [2:0]  irq_cfg;
  logic        irq_fw_latch;

  assign host_irq = (irq_cfg[0] && q_not_empty[1]) ||
                    (irq_cfg[1] && core_flags[3])  ||
                    (irq_cfg[2] && irq_fw_latch);

  wire sys_sel = (io_addr[7:5] == 3'b000);
  wire sys_we  = io_we && sys_sel;
  wire sys_re  = io_re && sys_sel;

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
    end else if (core_soft_rst) begin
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

      if (sys_re && io_addr[4:0] == 5'h04) begin
        global_timer_latch <= global_timer[23:8];
      end

      if (sys_we) begin
        case (io_addr[4:0])
          5'h03: begin
            if (io_wdata[0]) irq_fw_latch <= 1'b0;
            if (io_wdata[1]) irq_fw_latch <= 1'b1;
          end
          5'h0A: gpio_out_lo <= io_wdata;
          5'h0B: gpio_out_hi <= io_wdata[5:0];
          5'h0C: gpio_oe_lo  <= io_wdata;
          5'h0D: gpio_oe_hi  <= io_wdata[5:0];
          5'h0E: gpio_out_lo <= gpio_out_lo | io_wdata;
          5'h0F: gpio_out_lo <= gpio_out_lo & ~io_wdata;
          5'h10, 5'h11, 5'h12, 5'h13,
          5'h14, 5'h15, 5'h16, 5'h17: scratch[io_addr[2:0]] <= io_wdata;
          5'h18: irq_cfg <= io_wdata[2:0];
          default: ;
        endcase
      end
    end
  end

  logic [7:0] sys_rdata;
  always_comb begin
    case (io_addr[4:0])
      5'h00: sys_rdata = ev_bank0;
      5'h01: sys_rdata = ev_bank1;
      5'h02: sys_rdata = ev_bank2;
      5'h03: sys_rdata = {4'b0, core_flags};
      5'h04: sys_rdata = global_timer[7:0];
      5'h05: sys_rdata = global_timer_latch[7:0];
      5'h06: sys_rdata = global_timer_latch[15:8];
      5'h08: sys_rdata = pin_sync[7:0];
      5'h09: sys_rdata = {3'b0, pin_sync[12:8]};
      5'h0A: sys_rdata = gpio_out_lo;
      5'h0B: sys_rdata = {2'b0, gpio_out_hi};
      5'h0C: sys_rdata = gpio_oe_lo;
      5'h0D: sys_rdata = {2'b0, gpio_oe_hi};
      5'h10, 5'h11, 5'h12, 5'h13,
      5'h14, 5'h15, 5'h16, 5'h17: sys_rdata = scratch[io_addr[2:0]];
      5'h18: sys_rdata = {5'b0, irq_cfg};
      default: sys_rdata = 8'd0;
    endcase
  end

  // ---- Plane 1: PSM-16 Control Core ----
  flex_psm16 u_core (
      .clk         (clk),
      .rst_n       (rst_n),
      .soft_rst    (core_soft_rst),
      .run         (core_run),
      .imem_en     (psm_imem_en),
      .imem_addr   (psm_imem_addr),
      .imem_rdata  (imem_rdata),
      .io_re       (psm_io_re),
      .io_we       (psm_io_we),
      .io_addr     (psm_io_addr),
      .io_wdata    (psm_io_wdata),
      .io_rdata    (io_rdata),
      .q_ld        (psm_q_ld),
      .q_st        (psm_q_st),
      .q_auto_inc  (psm_q_inc),
      .q_sel       (psm_q_sel),
      .q_wdata     (psm_q_wdata),
      .q_rdata     (psm_q_rdata),
      .ev_bank0    (ev_bank0),
      .ev_bank1    (ev_bank1),
      .ev_bank2    (ev_bank2),
      .ev_bank3    (ev_bank3),
      .pin_in      (pin_sync),
      .tm_clr_pulse(tm_clr_pulse),
      .pc_out      (core_pc),
      .flags_out   (core_flags),
      .halted_out  (core_halted),
      .irq_pulse   (core_irq_pulse),
      .dmem_busy   (dmem_busy)
  );
  wire _unused_dmem_busy = dmem_busy;

  // ---- Plane 2A: 4x Polymorphic Shifters (0x20..0x5F) ----
  logic [7:0] sh_rdata [0:3];
  genvar gi;
  generate
    for (gi = 0; gi < 4; gi = gi + 1) begin : gen_sh
      wire sh_sel_i = (io_addr[7:4] == (4'h2 + gi[3:0]));
      flex_shifter u_sh (
          .clk            (clk),
          .rst_n          (rst_n),
          .soft_rst       (core_soft_rst),
          .reg_we         (io_we && sh_sel_i),
          .reg_re         (io_re && sh_sel_i),
          .reg_addr       (io_addr[3:0]),
          .reg_wdata      (io_wdata),
          .reg_rdata      (sh_rdata[gi]),
          .tm_shift_rise  (tm_shift_rise),
          .tm_shift_fall  (tm_shift_fall),
          .tm_load_pulse  (tm_load_pulse),
          .tm_store_pulse (tm_store_pulse),
          .pin_in         (pin_sync),
          .chain_in       ((gi < 3) ? sh_tx_out[gi + 1] : 1'b1),
          .assist_rx_bit  (assist_rx_bit),
          .assist_rx_valid(assist_rx_valid),
          .assist_rx_en   (assist_rx_en[gi]),
          .assist_tx_stall(assist_tx_stall[gi]),
          .tx_out         (sh_tx_out[gi]),
          .tx_shift_pulse (sh_tx_shift[gi]),
          .rx_shift_pulse (sh_rx_shift[gi]),
          .rx_bit_sampled (sh_rx_bit[gi]),
          .lut4_out       (sh_lut4_out[gi]),
          .buf_loaded     (sh_buf_loaded[gi]),
          .sh_flag        (sh_flag[gi])
      );
    end
  endgenerate

  // ---- Plane 2B: 4x Dual-Mode Fractional Timers (0x60..0x9F) ----
  logic [7:0] tm_rdata [0:3];
  generate
    for (gi = 0; gi < 4; gi = gi + 1) begin : gen_tm
      wire tm_sel_i = (io_addr[7:4] == (4'h6 + gi[3:0]));
      flex_timer #(.IDX(gi)) u_tm (
          .clk           (clk),
          .rst_n         (rst_n),
          .soft_rst      (core_soft_rst),
          .reg_we        (io_we && tm_sel_i),
          .reg_addr      (io_addr[3:0]),
          .reg_wdata     (io_wdata),
          .reg_rdata     (tm_rdata[gi]),
          .pin_in        (pin_sync),
          .pin_rise      (pin_rise),
          .pin_fall      (pin_fall),
          .sh_buf_loaded (sh_buf_loaded),
          .tm_active_all (tm_active),
          .wait_clr_pulse(tm_clr_pulse[gi]),
          .tm_out        (tm_out[gi]),
          .tm_active     (tm_active[gi]),
          .tm_shift_rise (tm_shift_rise[gi]),
          .tm_shift_fall (tm_shift_fall[gi]),
          .tm_load_pulse (tm_load_pulse[gi]),
          .tm_store_pulse(tm_store_pulse[gi]),
          .tm_flag       (tm_flag[gi])
      );
    end
  endgenerate

  // ---- Plane 2C: Shared Bit-Assist Unit (0xA0..0xBF) ----
  logic [7:0] ba_rdata;
  wire ba_sel = (io_addr[7:5] == 3'b101);
  flex_bitassist u_bitassist (
      .clk            (clk),
      .rst_n          (rst_n),
      .soft_rst       (core_soft_rst),
      .reg_we         (io_we && ba_sel),
      .reg_addr       (io_addr[4:0]),
      .reg_wdata      (io_wdata),
      .reg_rdata      (ba_rdata),
      .sh_tx_out      (sh_tx_out),
      .sh_tx_shift    (sh_tx_shift),
      .sh_rx_shift    (sh_rx_shift),
      .sh_rx_bit      (sh_rx_bit),
      .tm_shift_rise  (tm_shift_rise),
      .tm_shift_fall  (tm_shift_fall),
      .pin_in         (pin_sync),
      .pin_rise       (pin_rise),
      .pin_fall       (pin_fall),
      .assist_tx_stall(assist_tx_stall),
      .assist_rx_en   (assist_rx_en),
      .assist_rx_bit  (assist_rx_bit),
      .assist_rx_valid(assist_rx_valid),
      .assist_tx_p    (assist_tx_p),
      .assist_tx_n    (assist_tx_n),
      .assist_ev      (assist_ev)
  );

  // ---- DMEM Queue Engine (Macro 2, 0xC0..0xDF) ----
  logic [7:0] q_rdata;
  wire q_sel = (io_addr[7:5] == 3'b110);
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

  // ---- Output-Centric Pin Matrix & Sync (0xE0..0xFF) ----
  logic [7:0] pm_rdata;
  logic [5:0] uo_proto_out;
  wire pm_sel = (io_addr[7:5] == 3'b111);
  flex_pinmux u_pinmux (
      .clk         (clk),
      .rst_n       (rst_n),
      .soft_rst    (core_soft_rst),
      .reg_we      (io_we && pm_sel),
      .reg_addr    (io_addr[4:0]),
      .reg_wdata   (io_wdata),
      .reg_rdata   (pm_rdata),
      .gpio_out_lo (gpio_out_lo),
      .gpio_out_hi (gpio_out_hi),
      .gpio_oe_lo  (gpio_oe_lo),
      .sh_tx_out   (sh_tx_out),
      .tm_out      (tm_out),
      .assist_tx_p (assist_tx_p),
      .assist_tx_n (assist_tx_n),
      .lut4_out    (sh_lut4_out),
      .uio_in      (uio_in),
      .ui_proto_in (ui_in[7:3]),
      .uio_out     (uio_out),
      .uio_oe      (uio_oe),
      .uo_proto_out(uo_proto_out),
      .pin_sync    (pin_sync),
      .pin_rise    (pin_rise),
      .pin_fall    (pin_fall),
      .pin_ev_flags(pin_ev_flags)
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

  // ---- 256-Port I/O Readback Mux ----
  always_comb begin
    case (io_addr[7:4])
      4'h0, 4'h1: io_rdata = sys_rdata;
      4'h2:       io_rdata = sh_rdata[0];
      4'h3:       io_rdata = sh_rdata[1];
      4'h4:       io_rdata = sh_rdata[2];
      4'h5:       io_rdata = sh_rdata[3];
      4'h6:       io_rdata = tm_rdata[0];
      4'h7:       io_rdata = tm_rdata[1];
      4'h8:       io_rdata = tm_rdata[2];
      4'h9:       io_rdata = tm_rdata[3];
      4'hA, 4'hB: io_rdata = ba_rdata;
      4'hC, 4'hD: io_rdata = q_rdata;
      4'hE, 4'hF: io_rdata = pm_rdata;
    endcase
  end

  assign uo_out = {uo_proto_out, host_irq, host_miso};

endmodule

`default_nettype wire
