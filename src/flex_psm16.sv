/*
 * Copyright (c) 2026 segfault610
 * SPDX-License-Identifier: Apache-2.0
 *
 * PSM-16 Control Plane Core:
 *   - Strictly 2-cycle T-state execution (even for single-port DMEM LD via overlapped fetch!)
 *   - Zero pipeline hazards, zero forwarding muxes, zero branch mispredicts
 *   - 8 x 8-bit registers (r0..r7), 10-bit PC, 8-deep x 10-bit hardware call stack
 *   - Folded 3-group 8-bit ALU (Logic / single 8b Adder / Shift-Unary)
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
  // Eliminates the 7.5 ns SRAM A_CLK->A_DOUT delay from the execute/IO/ALU critical path.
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

  // Instruction decode (active in S_EXEC, driven purely from registered ir_reg!)
  logic [15:0] ins;
  logic [2:0]  top3;
  logic [4:0]  op5;
  logic [2:0]  rx_idx, ry_idx, cc_idx;
  logic [7:0]  imm8;
  logic [9:0]  addr10;
  logic [3:0]  alu_op;
  logic [4:0]  sh_op;
  logic [3:0]  sys_op;
  logic [7:0]  op_a, op_b;

  assign ins    = ir_reg;
  assign top3   = ins[15:13];
  assign op5    = ins[15:11];
  assign rx_idx = ins[10:8];
  assign ry_idx = ins[7:5];
  assign cc_idx = ins[12:10];
  assign imm8   = ins[7:0];
  assign addr10 = ins[9:0];
  assign sh_op  = ins[4:0];
  assign sys_op = ins[3:0];

  logic is_alu_imm, is_io_imm, is_dmem_op, is_wait_op, is_alu_reg, is_io_ind, is_shift_op;
  logic is_jump, is_call, is_ret_sys;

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
  assign op_a   = regs[rx_idx];
  assign op_b   = is_alu_imm ? imm8 : regs[ry_idx];

  // Condition evaluation
  logic cond_met;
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

  // ---- Folded 3-Group 8-bit ALU ----
  // Group 1: Logic
  logic [7:0] logic_res;
  logic       logic_c;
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
      default:  logic_res = op_b;
    endcase
  end

  // Group 2: Single 8-bit Adder (shared by ADD, ADDC, SUB, SUBC, CMP, INC, DEC)
  logic       arith_sub;
  logic       arith_cin;
  logic [7:0] arith_b_in;
  logic [8:0] arith_sum;
  logic [7:0] arith_res;
  logic       arith_cout;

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
  logic [7:0] shift_res;
  logic       shift_c;
  logic       shift_upd_c;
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

  // ---- Wait Event Evaluation (shared between S_EXEC entry and S_WAIT) ----
  logic       cur_wait_is_t;
  logic [2:0] cur_wait_ccc;
  logic [7:0] cur_wait_mask;
  logic       wait_wake;
  logic       wait_tm_hit;
  logic       wait_early_e;
  logic [1:0] wait_tm_idx;
  logic       wait_aclr;

  assign cur_wait_is_t = (state == S_WAIT) ? wait_is_t : op5[0];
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

  // Pre-fetch IMEM during S_EXEC (for exec_next_pc); refill on initial boot or after run=0 pause
  logic need_refill;
  assign need_refill = ((state == S_FETCH) && !imem_prefetched) ||
                       ((state == S_LD_WB) && !imem_prefetched) ||
                       ((state == S_WAIT)  && !imem_prefetched && !ir_loaded);
  assign imem_en   = active && ((state == S_EXEC) || need_refill);
  assign imem_addr = (state == S_EXEC) ? exec_next_pc : pc;

  // 256-port I/O bus
  assign io_re    = active && (state == S_EXEC) && ((is_io_imm && !op5[0]) || (is_io_ind && !ins[0]));
  assign io_we    = active && (state == S_EXEC) && ((is_io_imm &&  op5[0]) || (is_io_ind &&  ins[0]));
  assign io_addr  = is_io_imm ? imm8 : regs[ry_idx];
  assign io_wdata = op_a;

  // DMEM queue op
  assign q_ld       = active && (state == S_EXEC) && is_dmem_op && !op5[0];
  assign q_st       = active && (state == S_EXEC) && is_dmem_op &&  op5[0];
  assign q_auto_inc = ins[3];
  assign q_sel      = ins[2:0];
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
        // Host SPI may access IMEM while !run; invalidate unlatched SRAM output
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
              state           <= S_EXEC; // IMEM[pc] was pre-fetched in parallel with DMEM LD!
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
              state <= S_EXEC; // Zero-jitter wake: ir_reg already holds IMEM[pc]!
            end
          end

          S_EXEC: begin
            imem_prefetched <= 1'b1; // Pre-fetched exec_next_pc on this very edge!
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
              if (!op5[0]) begin
                // LD: DMEM read issued now; capture & fetch next PC in S_LD_WB (still 2 cycles total!)
                ld_dst <= rx_idx;
                state  <= S_LD_WB;
              end else begin
                // ST: DMEM write issued now
                state <= S_FETCH;
              end
            end else if (is_wait_op) begin
              pc <= next_pc;
              if (wait_wake) begin
                if (op5[0]) begin
                  // WAIT_T: already expired on entry -> sticky MISSED!
                  if (wait_tm_hit) flag_m <= 1'b1;
                  flag_e <= wait_early_e;
                end
                state <= S_FETCH;
              end else begin
                wait_is_t <= op5[0];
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

  // Mutual exclusion of I/O and DMEM Queue strobes
  always_comb begin
    assert(!(io_re && io_we));
    assert(!(q_ld && q_st));
    assert(!((io_re || io_we) && (q_ld || q_st)));
  end

  always_ff @(posedge clk) begin
    if (f_past_valid && $past(rst_n) && rst_n && !$past(soft_rst) && !soft_rst) begin
      // PC and SP frozen when stopped or halted
      if (!$past(run) || $past(halted)) begin
        assert(pc == $past(pc));
        assert(sp == $past(sp));
      end
      // Strictly 2-cycle T-state once booted: prefetched S_FETCH / S_LD_WB ALWAYS advance to S_EXEC in 1 cycle!
      if ($past(run) && !$past(halted)) begin
        if (($past(state) == S_FETCH || $past(state) == S_LD_WB) && $past(imem_prefetched)) begin
          assert(state == S_EXEC);
        end
      end
      // Sticky MISSED deadline flag never drops unless CLR_M executed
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
