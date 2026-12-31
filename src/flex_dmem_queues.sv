/*
 * Copyright (c) 2026 segfault610
 * SPDX-License-Identifier: Apache-2.0
 *
 * DMEM Virtual Ring Queue Engine (Q0..Q7 mapped into 2 KB flex_dmem SRAM):
 *   - Default out of reset: 8 x 256-byte ring queues (Q0=0x000..Q7=0x700), ready immediately!
 *   - Reconfigurable per queue via Q_CFG: size 16B..2048B, base in 64B blocks
 *   - Zero-stall arbitration: PSM has priority during S_EXEC DMEM ops (at most 1 in 2 cycles),
 *     Host SPI gets guaranteed slots on every other cycle (0 stalls for PSM, <=1 cycle wait for Host!)
 *   - Ports 0xC0..0xDF (4 ports per queue: DATA, COUNT/RESET, CFG, STATUS)
 */
`default_nettype none

module flex_dmem_queues (
    input  wire logic        clk,
    input  wire logic        rst_n,
    input  wire logic        soft_rst,

    // PSM direct queue instructions (LD / ST)
    input  wire logic        psm_ld,
    input  wire logic        psm_st,
    input  wire logic        psm_auto_inc,
    input  wire logic [2:0]  psm_qsel,
    input  wire logic [7:0]  psm_wdata,
    output logic [7:0]       psm_rdata,

    // PSM I/O bus register access (0xC0..0xDF, local offset 0x00..0x1F)
    input  wire logic        io_we,
    input  wire logic [4:0]  io_addr,
    input  wire logic [7:0]  io_wdata,
    output logic [7:0]       io_rdata,

    // Host SPI queue & raw DMEM interface
    input  wire logic        host_q_push,
    input  wire logic        host_q_pop,
    input  wire logic [2:0]  host_q_sel,
    input  wire logic        host_raw_req,
    input  wire logic        host_raw_we,
    input  wire logic [10:0] host_raw_addr,
    input  wire logic [7:0]  host_wdata,
    output logic             host_ack,      // 1-cycle ack when Host DMEM op is accepted
    output logic [7:0]       host_rdata,    // valid 1 cycle after host_ack on reads

    // Status outputs for Event Bus & Host SPI
    output logic [7:0]       q_not_empty,
    output logic [7:0]       q_full,
    output logic [7:0]       q_count_0,
    output logic [7:0]       q_count_1,
    output logic [63:0]      q_count_flat
);

  // Per-queue descriptors: 12-bit head/tail so full (2048 bytes) vs empty (0 bytes) is unambiguous!
  logic [11:0] q_head [0:7];
  logic [11:0] q_tail [0:7];
  logic [7:0]  q_cfg  [0:7]; // [2:0] size_code (0=16B..7=2048B), [7:3] base_blk (*64B)

  function automatic logic [10:0] mask_from_code(input logic [2:0] sc);
    mask_from_code = (11'd16 << sc) - 11'd1;
  endfunction

  // Compute occupancy, empty, full (1-bit power-of-2 check: cap=16<<sc -> bit (4+sc)!)
  logic [11:0] q_cnt [0:7];
  genvar g;
  generate
    for (g = 0; g < 8; g = g + 1) begin : gen_qstat
      assign q_cnt[g]       = q_head[g] - q_tail[g];
      assign q_not_empty[g] = (q_cnt[g] != 12'd0);
      assign q_full[g]      = q_cnt[g][4'd4 + {1'b0, q_cfg[g][2:0]}];
      assign q_count_flat[g*8 +: 8] = (|q_cnt[g][11:8]) ? 8'hFF : q_cnt[g][7:0];
    end
  endgenerate
  assign q_count_0 = q_count_flat[7:0];
  assign q_count_1 = q_count_flat[15:8];

  function automatic logic [10:0] calc_addr(
      input logic [7:0]  cfg,
      input logic [10:0] ptr
  );
    logic [10:0] base_addr;
    logic [10:0] mask;
    base_addr = {cfg[7:3], 6'd0};
    mask      = mask_from_code(cfg[2:0]);
    calc_addr = (base_addr + (ptr & mask)) & 11'h7FF;
  endfunction

  // Arbitration: PSM direct LD/ST has strict priority (1 cycle max -> zero PSM stalls!).
  // Host SPI executes on any cycle PSM is not doing LD/ST (guaranteed within <=1 cycle!).
  wire psm_active = psm_ld || psm_st;
  wire host_req   = host_q_push || host_q_pop || host_raw_req;
  wire host_grant = host_req && !psm_active;

  assign host_ack = host_grant;

  // Guard against pushing to full queue or popping empty queue
  wire host_push_ok = host_grant && host_q_push && !q_full[host_q_sel];
  wire host_pop_ok  = host_grant && host_q_pop  &&  q_not_empty[host_q_sel];
  wire psm_st_ok    = psm_st && (!psm_auto_inc || !q_full[psm_qsel]);
  wire psm_ld_ok    = psm_ld;

  // Single-port SRAM mux with ONE shared address calculator (cuts area & shortens SRAM addr path!)
  logic        sram_en;
  logic        sram_we;
  logic [10:0] sram_addr;
  logic [7:0]  sram_wdata;
  logic [7:0]  sram_rdata;

  wire [2:0]  act_qsel = psm_active ? psm_qsel : host_q_sel;
  wire        act_wr   = psm_active ? psm_st   : host_q_push;
  wire [10:0] act_ptr  = act_wr ? q_head[act_qsel][10:0] : q_tail[act_qsel][10:0];
  wire [10:0] q_sram_addr = calc_addr(q_cfg[act_qsel], act_ptr);

  always_comb begin
    sram_en    = 1'b0;
    sram_we    = 1'b0;
    sram_addr  = q_sram_addr;
    sram_wdata = 8'd0;
    if (psm_active) begin
      sram_en    = psm_st ? psm_st_ok : psm_ld_ok;
      sram_we    = psm_st;
      sram_wdata = psm_wdata;
    end else if (host_grant) begin
      if (host_raw_req) begin
        sram_en    = 1'b1;
        sram_we    = host_raw_we;
        sram_addr  = host_raw_addr;
        sram_wdata = host_wdata;
      end else if (host_q_push) begin
        sram_en    = host_push_ok;
        sram_we    = 1'b1;
        sram_wdata = host_wdata;
      end else if (host_q_pop) begin
        sram_en    = host_pop_ok;
        sram_we    = 1'b0;
      end
    end
  end

  flex_dmem u_mem (
      .clk  (clk),
      .en   (sram_en),
      .we   (sram_we),
      .addr (sram_addr),
      .wdata(sram_wdata),
      .rdata(sram_rdata)
  );

  assign psm_rdata  = sram_rdata;
  assign host_rdata = sram_rdata;

  // I/O register readback (0xC0..0xDF)
  wire [2:0] io_q   = io_addr[4:2];
  wire [1:0] io_off = io_addr[1:0];
  always_comb begin
    case (io_off)
      2'd0: io_rdata = sram_rdata; // last read alias
      2'd1: io_rdata = q_cnt[io_q][7:0];
      2'd2: io_rdata = q_cfg[io_q];
      2'd3: io_rdata = {2'b0, q_cnt[io_q][10:8], q_cnt[io_q][4'd3 + {1'b0, q_cfg[io_q][2:0]}],
                        q_full[io_q], q_not_empty[io_q]};
    endcase
  end

  integer i;
  always_ff @(posedge clk or negedge rst_n) begin
    if (!rst_n) begin
      for (i = 0; i < 8; i = i + 1) begin
        q_head[i] <= 12'd0;
        q_tail[i] <= 12'd0;
        // Default: 8 x 256B queues (size_code=4, base_blk=i*4)
        q_cfg[i]  <= {5'(i * 4), 3'd4};
      end
    end else if (soft_rst) begin
      for (i = 0; i < 8; i = i + 1) begin
        q_head[i] <= 12'd0;
        q_tail[i] <= 12'd0;
        q_cfg[i]  <= {5'(i * 4), 3'd4};
      end
    end else begin
      // PSM pointer updates
      if (psm_st_ok && psm_auto_inc) begin
        q_head[psm_qsel] <= q_head[psm_qsel] + 12'd1;
      end
      if (psm_ld_ok && psm_auto_inc && q_not_empty[psm_qsel]) begin
        q_tail[psm_qsel] <= q_tail[psm_qsel] + 12'd1;
      end

      // Host SPI pointer updates (never concurrent with PSM on same cycle!)
      if (host_push_ok) begin
        q_head[host_q_sel] <= q_head[host_q_sel] + 12'd1;
      end
      if (host_pop_ok) begin
        q_tail[host_q_sel] <= q_tail[host_q_sel] + 12'd1;
      end

      // I/O config / queue reset writes
      if (io_we) begin
        if (io_off == 2'd1) begin
          // Writing Q_COUNT resets that queue's pointers
          q_head[io_q] <= 12'd0;
          q_tail[io_q] <= 12'd0;
        end else if (io_off == 2'd2) begin
          q_cfg[io_q]  <= io_wdata;
          q_head[io_q] <= 12'd0;
          q_tail[io_q] <= 12'd0;
        end
      end
    end
  end

`ifdef FORMAL
  logic f_past_valid = 1'b0;
  always_ff @(posedge clk) f_past_valid <= 1'b1;
  always_comb begin
    if (!f_past_valid) assume(!rst_n);
    assume(!(psm_ld && psm_st));
    assume(!(io_we && (psm_ld || psm_st)));
    assume(({1'b0, host_q_push} + {1'b0, host_q_pop} + {1'b0, host_raw_req}) <= 2'd1);
    // Strict SRAM arbitration mutual exclusion
    assert(!((psm_ld || psm_st) && host_ack));
  end

  genvar fq;
  generate
    for (fq = 0; fq < 8; fq = fq + 1) begin : gen_f_q
      wire [11:0] f_cap = 12'd16 << q_cfg[fq][2:0];
      // Unbounded inductive invariant (holds in reset and preserved by every push/pop/cfg!)
      always_comb begin
        assert(q_cnt[fq] <= f_cap);
        assert(!(q_full[fq] && !q_not_empty[fq]));
      end
    end
  endgenerate
`endif
endmodule

`default_nettype wire
