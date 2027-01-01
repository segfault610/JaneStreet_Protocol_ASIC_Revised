/*
 * Copyright (c) 2026 segfault610
 * SPDX-License-Identifier: Apache-2.0
 *
 * PSM-16 Control Plane Core:
 *   - Strictly 2-cycle T-state execution (even for single-port DMEM LD via overlapped fetch!)
 *   - Zero pipeline hazards, zero forwarding muxes, zero branch mispredicts
 *   - 8 x 8-bit registers (r0..r7), 10-bit PC, 8-deep x 10-bit hardware call stack
 *   - Delegates decode to flex_psm16_decode and arithmetic/logic/shifts to flex_psm16_alu
 *   - Zero-jitter event WAIT and deadline-checked WAIT_T (sticky MISSED flag)
 */
`default_nettype none

module flex_psm16 (
    input  wire logic        clk,
    input  wire logic        rst_n,
    input  wire logic        soft_rst,
    input  wire logic        run,

    // IMEM synchronous read interface
    output logic             imem_en,
    output logic [9:0]       imem_addr,
    input  wire logic [15:0] imem_rdata,

    // 256-port 8-bit I/O bus
    output logic             io_re,
    output logic             io_we,
    output logic [7:0]       io_addr,
    output logic [7:0]       io_wdata,
    input  wire logic [7:0]  io_rdata,

    // DMEM Queue interface (LD takes 1-cycle registered read, overlapped with next IMEM fetch)
    output logic             q_ld,
    output logic             q_st,
    output logic             q_auto_inc,
    output logic [2:0]       q_sel,
    output logic [7:0]       q_wdata,
    input  wire logic [7:0]  q_rdata,

    // Event & Wait inputs
    input  wire logic [7:0]  ev_bank0,    // {tm_flag[3:0], sh_flag[3:0]}
    input  wire logic [7:0]  ev_bank1,    // {q_ne[3:0], pin_ev[3:0]}
    input  wire logic [7:0]  ev_bank2,    // {q_ne[0], assist_ev, tm_flag[1:0], sh_flag[3:0]}
    input  wire logic [7:0]  ev_bank3,    // {q_ne[7:4], q_full[3:0]}
    input  wire logic [12:0] pin_in,      // synchronized P0..P12
    output logic [3:0]       tm_clr_pulse,// auto-clear timer flag on WAIT_T wake

    // Core status / debug
    output logic [9:0]       pc_out,
    output logic [3:0]       flags_out,   // {M, E, C, Z}
    output logic             halted_out,
    output logic             irq_pulse,
    output logic             dmem_busy    // 1 during S_EXEC when accessing DMEM (arbitration)
);
  typedef enum logic [1:0] {
    S_FETCH = 2'd0,
    S_EXEC  = 2'd1,
    S_LD_WB = 2'd2,
    S_WAIT  = 2'd3
  } state_t;

  state_t      state;
  logic [9:0]  pc;
  logic [7:0]  regs [0:7];
  logic [9:0]  stack [0:7];
  logic [2:0]  sp;
  logic        flag_z, flag_c, flag_e, flag_m;
  logic        halted;

  // Registered instruction register + pre-fetch state:
  // IMEM is pre-fetched during S_EXEC for exec_next_pc, so imem_rdata ONLY feeds ir_reg[15:0].D!
  logic [15:0] ir_reg;
  logic        imem_prefetched;
  logic        ir_loaded;

  // Latched LD destination and WAIT parameters
  logic [2:0]  ld_dst;
  logic        wait_is_t;
  logic [2:0]  wait_ccc;
  logic [7:0]  wait_mask;

  assign pc_out     = pc;
  assign flags_out  = {flag_m, flag_e, flag_c, flag_z};
  assign halted_out = halted;

  // ---- Instruction Decode Submodule ----
  logic       op_bit0;
  logic [2:0] rx_idx, ry_idx;
  logic [7:0] imm8;
  logic [9:0] addr10;
  logic [3:0] alu_op;
  logic [4:0] sh_op;
  logic [3:0] sys_op;
  logic       is_alu_imm, is_io_imm, is_dmem_op, is_wait_op, is_alu_reg, is_io_ind, is_shift_op;
  logic       is_jump, is_call, is_ret_sys, cond_met;

  flex_psm16_decode u_decode (
      .ins         (ir_reg),
      .flag_z      (flag_z),
      .flag_c      (flag_c),
      .flag_e      (flag_e),
      .flag_m      (flag_m),
      .op_bit0     (op_bit0),
      .rx_idx      (rx_idx),
      .ry_idx      (ry_idx),
      .imm8        (imm8),
      .addr10      (addr10),
      .alu_op      (alu_op),
      .sh_op       (sh_op),
      .sys_op      (sys_op),
      .is_alu_imm  (is_alu_imm),
      .is_io_imm   (is_io_imm),
      .is_dmem_op  (is_dmem_op),
      .is_wait_op  (is_wait_op),
      .is_alu_reg  (is_alu_reg),
      .is_io_ind   (is_io_ind),
      .is_shift_op (is_shift_op),
      .is_jump     (is_jump),
      .is_call     (is_call),
      .is_ret_sys  (is_ret_sys),
      .cond_met    (cond_met)
  );

  wire [7:0] op_a = regs[rx_idx];
  wire [7:0] op_b = is_alu_imm ? imm8 : regs[ry_idx];

  // ---- Folded 3-Group 8-bit ALU Submodule ----
  logic [7:0] logic_res, arith_res, shift_res;
  logic       logic_c, arith_cout, shift_c, shift_upd_c;

  flex_psm16_alu u_alu (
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

  // ---- Wait Event Evaluation (shared between S_EXEC entry and S_WAIT) ----
  logic       cur_wait_is_t;
  logic [2:0] cur_wait_ccc;
  logic [7:0] cur_wait_mask;
  logic       wait_wake;
  logic       wait_tm_hit;
  logic       wait_early_e;
  logic [1:0] wait_tm_idx;
  logic       wait_aclr;

  assign cur_wait_is_t = (state == S_WAIT) ? wait_is_t : op_bit0;
  assign cur_wait_ccc  = (state == S_WAIT) ? wait_ccc  : rx_idx;
  assign cur_wait_mask = (state == S_WAIT) ? wait_mask : imm8;
  assign wait_tm_idx   = cur_wait_ccc[1:0];
  assign wait_aclr     = cur_wait_ccc[2];
  assign wait_tm_hit   = ev_bank0[4 + wait_tm_idx];

  always_comb begin
    wait_wake    = 1'b0;
    wait_early_e = 1'b0;
    if (!cur_wait_is_t) begin
      case (cur_wait_ccc)
        3'd0: wait_wake = |(ev_bank0 & cur_wait_mask);
        3'd1: wait_wake = |(ev_bank1 & cur_wait_mask);
        3'd2: wait_wake = |(ev_bank2 & cur_wait_mask);
        3'd3: wait_wake = ~|(ev_bank0 & cur_wait_mask);
        3'd4: wait_wake = |(ev_bank3 & cur_wait_mask);
        3'd5: wait_wake = |(pin_in[7:0] & cur_wait_mask);
        3'd6: wait_wake = |((~pin_in[7:0]) & cur_wait_mask);
        3'd7: wait_wake = |(pin_in[12:8] & cur_wait_mask[4:0]);
      endcase
    end else begin
      wait_wake    = wait_tm_hit || (|(ev_bank0 & cur_wait_mask));
      wait_early_e = !wait_tm_hit;
    end
  end

  // ---- Next-PC Pre-Computation (for S_EXEC IMEM pre-fetch) ----
  logic [9:0] next_pc;
  logic [9:0] exec_next_pc;
  assign next_pc = pc + 10'd1;

  always_comb begin
    exec_next_pc = next_pc;
    if ((is_jump || is_call) && cond_met) begin
      exec_next_pc = addr10;
    end else if (is_ret_sys && (sys_op == flex_pkg::SYS_RET) && cond_met) begin
      exec_next_pc = stack[sp - 3'd1];
    end
  end

  // ---- Combinational Memory & I/O Control ----
  logic active;
  assign active = run && !halted;

  logic need_refill;
  assign need_refill = ((state == S_FETCH) && !imem_prefetched) ||
                       ((state == S_LD_WB) && !imem_prefetched) ||
                       ((state == S_WAIT)  && !imem_prefetched && !ir_loaded);
  assign imem_en   = active && ((state == S_EXEC) || need_refill);
  assign imem_addr = (state == S_EXEC) ? exec_next_pc : pc;

  // 256-port I/O bus
  assign io_re    = active && (state == S_EXEC) && ((is_io_imm && !op_bit0) || (is_io_ind && !ir_reg[0]));
  assign io_we    = active && (state == S_EXEC) && ((is_io_imm &&  op_bit0) || (is_io_ind &&  ir_reg[0]));
  assign io_addr  = is_io_imm ? imm8 : regs[ry_idx];
  assign io_wdata = op_a;

  // DMEM queue op
  assign q_ld       = active && (state == S_EXEC) && is_dmem_op && !op_bit0;
  assign q_st       = active && (state == S_EXEC) && is_dmem_op &&  op_bit0;
  assign q_auto_inc = ir_reg[3];
  assign q_sel      = ir_reg[2:0];
  assign q_wdata    = op_a;
  assign dmem_busy  = q_ld || q_st;

  // Timer auto-clear pulse on WAIT_T wake
  always_comb begin
    tm_clr_pulse = 4'b0000;
    if (active && cur_wait_is_t && wait_aclr && wait_tm_hit) begin
      if ((state == S_EXEC && is_wait_op) || (state == S_WAIT && wait_wake && (ir_loaded || imem_prefetched))) begin
        tm_clr_pulse[wait_tm_idx] = 1'b1;
      end
    end
  end

  // ---- Sequential Core State ----
  integer i;
  always_ff @(posedge clk or negedge rst_n) begin
    if (!rst_n) begin
      state           <= S_FETCH;
      pc              <= 10'd0;
      sp              <= 3'd0;
      flag_z          <= 1'b0;
      flag_c          <= 1'b0;
      flag_e          <= 1'b0;
      flag_m          <= 1'b0;
      halted          <= 1'b0;
      irq_pulse       <= 1'b0;
      ir_reg          <= 16'd0;
      imem_prefetched <= 1'b0;
      ir_loaded       <= 1'b0;
      ld_dst          <= 3'd0;
      wait_is_t       <= 1'b0;
      wait_ccc        <= 3'd0;
      wait_mask       <= 8'd0;
      for (i = 0; i < 8; i = i + 1) begin
        regs[i]  <= 8'd0;
        stack[i] <= 10'd0;
      end
    end else if (soft_rst) begin
      state           <= S_FETCH;
      pc              <= 10'd0;
      sp              <= 3'd0;
      flag_z          <= 1'b0;
      flag_c          <= 1'b0;
      flag_e          <= 1'b0;
      flag_m          <= 1'b0;
      halted          <= 1'b0;
      irq_pulse       <= 1'b0;
      ir_reg          <= 16'd0;
      imem_prefetched <= 1'b0;
      ir_loaded       <= 1'b0;
      ld_dst          <= 3'd0;
      wait_is_t       <= 1'b0;
      wait_ccc        <= 3'd0;
      wait_mask       <= 8'd0;
      for (i = 0; i < 8; i = i + 1) begin
        regs[i]  <= 8'd0;
        stack[i] <= 10'd0;
      end
    end else begin
      irq_pulse <= 1'b0;
      if (!active) begin
        imem_prefetched <= 1'b0;
      end else begin
        case (state)
          S_FETCH: begin
            if (imem_prefetched) begin
              ir_reg          <= imem_rdata;
              imem_prefetched <= 1'b0;
              ir_loaded       <= 1'b1;
              state           <= S_EXEC;
            end else begin
              imem_prefetched <= 1'b1;
            end
          end

          S_LD_WB: begin
            regs[ld_dst] <= q_rdata;
            if (imem_prefetched) begin
              ir_reg          <= imem_rdata;
              imem_prefetched <= 1'b0;
              ir_loaded       <= 1'b1;
              state           <= S_EXEC;
            end else begin
              imem_prefetched <= 1'b1;
              state           <= S_FETCH;
            end
          end

          S_WAIT: begin
            if (imem_prefetched) begin
              ir_reg          <= imem_rdata;
              imem_prefetched <= 1'b0;
              ir_loaded       <= 1'b1;
            end else if (!ir_loaded) begin
              imem_prefetched <= 1'b1;
            end
            if (wait_wake && (ir_loaded || imem_prefetched)) begin
              if (wait_is_t) begin
                flag_e <= wait_early_e;
              end
              state <= S_EXEC;
            end
          end

          S_EXEC: begin
            imem_prefetched <= 1'b1;
            ir_loaded       <= 1'b0;
            if (is_alu_imm || is_alu_reg) begin
              pc    <= next_pc;
              state <= S_FETCH;
              if (alu_op <= flex_pkg::ALU_TEST) begin
                if (alu_op != flex_pkg::ALU_TEST) regs[rx_idx] <= logic_res;
                if (alu_op != flex_pkg::ALU_LOAD) begin
                  flag_z <= (logic_res == 8'd0);
                  flag_c <= logic_c;
                end
              end else begin
                if (alu_op != flex_pkg::ALU_CMP) regs[rx_idx] <= arith_res;
                flag_z <= (arith_res == 8'd0);
                flag_c <= arith_cout;
              end
            end else if (is_io_imm || is_io_ind) begin
              if (io_re) regs[rx_idx] <= io_rdata;
              pc    <= next_pc;
              state <= S_FETCH;
            end else if (is_dmem_op) begin
              pc <= next_pc;
              if (!op_bit0) begin
                ld_dst <= rx_idx;
                state  <= S_LD_WB;
              end else begin
                state <= S_FETCH;
              end
            end else if (is_wait_op) begin
              pc <= next_pc;
              if (wait_wake) begin
                if (op_bit0) begin
                  if (wait_tm_hit) flag_m <= 1'b1;
                  flag_e <= wait_early_e;
                end
                state <= S_FETCH;
              end else begin
                wait_is_t <= op_bit0;
                wait_ccc  <= rx_idx;
                wait_mask <= imm8;
                state     <= S_WAIT;
              end
            end else if (is_shift_op) begin
              regs[rx_idx] <= shift_res;
              flag_z       <= (shift_res == 8'd0);
              if (shift_upd_c) flag_c <= shift_c;
              pc    <= next_pc;
              state <= S_FETCH;
            end else if (is_jump) begin
              pc    <= cond_met ? addr10 : next_pc;
              state <= S_FETCH;
            end else if (is_call) begin
              if (cond_met) begin
                stack[sp] <= next_pc;
                sp        <= sp + 3'd1;
                pc        <= addr10;
              end else begin
                pc <= next_pc;
              end
              state <= S_FETCH;
            end else if (is_ret_sys) begin
              state <= S_FETCH;
              case (sys_op)
                flex_pkg::SYS_RET: begin
                  if (cond_met) begin
                    sp <= sp - 3'd1;
                    pc <= stack[sp - 3'd1];
                  end else begin
                    pc <= next_pc;
                  end
                end
                flex_pkg::SYS_NOP:     pc <= next_pc;
                flex_pkg::SYS_CLR_M:   begin flag_m <= 1'b0; pc <= next_pc; end
                flex_pkg::SYS_SET_IRQ: begin irq_pulse <= 1'b1; pc <= next_pc; end
                flex_pkg::SYS_HALT:    begin halted <= 1'b1; pc <= next_pc; end
                flex_pkg::SYS_SET_E:   begin flag_e <= 1'b1; pc <= next_pc; end
                flex_pkg::SYS_CLR_E:   begin flag_e <= 1'b0; pc <= next_pc; end
                flex_pkg::SYS_CLR_C:   begin flag_c <= 1'b0; pc <= next_pc; end
                flex_pkg::SYS_SET_C:   begin flag_c <= 1'b1; pc <= next_pc; end
                default:               pc <= next_pc;
              endcase
            end else begin
              pc    <= next_pc;
              state <= S_FETCH;
            end
          end
        endcase
      end
    end
  end

`ifdef FORMAL
  logic f_past_valid = 1'b0;
  always_ff @(posedge clk) f_past_valid <= 1'b1;
  always_comb if (!f_past_valid) assume(!rst_n);

  always_comb begin
    assert(!(io_re && io_we));
    assert(!(q_ld && q_st));
    assert(!((io_re || io_we) && (q_ld || q_st)));
  end

  always_ff @(posedge clk) begin
    if (f_past_valid && $past(rst_n) && rst_n && !$past(soft_rst) && !soft_rst) begin
      if (!$past(run) || $past(halted)) begin
        assert(pc == $past(pc));
        assert(sp == $past(sp));
      end
      if ($past(run) && !$past(halted)) begin
        if (($past(state) == S_FETCH || $past(state) == S_LD_WB) && $past(imem_prefetched)) begin
          assert(state == S_EXEC);
        end
      end
      if ($past(flag_m) && !flag_m) begin
        assert($past(state) == S_EXEC);
        assert($past(ir_reg[15:13]) == 3'b111);
        assert($past(ir_reg[3:0]) == flex_pkg::SYS_CLR_M);
      end
    end
  end
`endif
endmodule

`default_nettype wire
