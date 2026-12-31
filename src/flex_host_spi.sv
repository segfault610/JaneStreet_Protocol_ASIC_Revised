/*
 * Copyright (c) 2026 segfault610
 * SPDX-License-Identifier: Apache-2.0
 *
 * Host SPI Target Interface (Mode 0, up to 15 MHz @ 60 MHz sysclk):
 *   - ui_in[0]=host_sck, ui_in[1]=host_cs_n, ui_in[2]=host_mosi -> 2-FF synchronized
 *   - uo_out[0]=host_miso (updates cleanly on synchronized SCK falling edge)
 *   - Commands:
 *       0x00       GET_ID         -> 'F','P','S','M'
 *       0x01       GET_STATUS     -> status, pc_lo, pc_hi, q0_cnt, q1_cnt
 *       0x02       SET_CTRL       -> {5'b0, irq_clr, soft_rst, run}
 *       0x10       WRITE_IMEM     -> addr_lo, addr_hi, (lo, hi)*
 *       0x11       READ_IMEM      -> addr_lo, addr_hi, dummy, (lo, hi)*
 *       0x20..0x27 PUSH_QUEUE(q)  -> data*
 *       0x30..0x37 POP_QUEUE(q)   -> dummy, data*
 *       0x40       GET_QCOUNTS    -> q0..q7 counts (8 bytes)
 *       0x50       WRITE_DMEM_RAW -> addr_lo, addr_hi, data*
 *       0x51       READ_DMEM_RAW  -> addr_lo, addr_hi, dummy, data*
 *       0x60       WRITE_IO       -> port8, val8
 *       0x61       READ_IO        -> port8, dummy, val8
 */
`default_nettype none

module flex_host_spi (
    input  wire logic        clk,
    input  wire logic        rst_n,

    // Physical Host SPI pins
    input  wire logic        host_sck,
    input  wire logic        host_cs_n,
    input  wire logic        host_mosi,
    output logic             host_miso,

    // Core control & status
    output logic             core_run,
    output logic             core_soft_rst,
    output logic             irq_clr_pulse,
    input  wire logic        core_halted,
    input  wire logic        core_missed,
    input  wire logic        irq_active,
    input  wire logic        q1_ne,
    input  wire logic        q0_full,
    input  wire logic [9:0]  core_pc,
    input  wire logic [63:0] q_count_flat,

    // IMEM host access (active when core_run == 0)
    output logic             imem_en,
    output logic             imem_we,
    output logic [1:0]       imem_be,
    output logic [9:0]       imem_addr,
    output logic [15:0]      imem_wdata,
    input  wire logic [15:0] imem_rdata,

    // DMEM Queue & Raw host access (interleaved live with PSM!)
    output logic             dmem_q_push,
    output logic             dmem_q_pop,
    output logic [2:0]       dmem_q_sel,
    output logic             dmem_raw_req,
    output logic             dmem_raw_we,
    output logic [10:0]      dmem_raw_addr,
    output logic [7:0]       dmem_wdata,
    input  wire logic        dmem_ack,
    input  wire logic [7:0]  dmem_rdata,

    // Debug I/O bus peek/poke (when core halted)
    output logic             dbg_io_we,
    output logic             dbg_io_re,
    output logic [7:0]       dbg_io_addr,
    output logic [7:0]       dbg_io_wdata,
    input  wire logic [7:0]  dbg_io_rdata
);
  // 2-FF synchronizers for SPI inputs
  logic [2:0] sck_s;
  logic [1:0] cs_s, mosi_s;
  always_ff @(posedge clk or negedge rst_n) begin
    if (!rst_n) begin
      sck_s  <= 3'b000;
      cs_s   <= 2'b11;
      mosi_s <= 2'b00;
    end else begin
      sck_s  <= {sck_s[1:0],  host_sck};
      cs_s   <= {cs_s[0],     host_cs_n};
      mosi_s <= {mosi_s[0],   host_mosi};
    end
  end

  wire cs_active = !cs_s[1];
  wire sck_rise  =  sck_s[1] && !sck_s[2];
  wire mosi_bit  = mosi_s[1];

  // Byte shift registers
  logic [6:0] rx_shift;
  logic [7:0] tx_shift;
  logic [7:0] tx_next;       // preloaded byte shifted out starting next byte
  logic       tx_load_pend;  // 1 between byte boundary and first SCK rise of next byte
  logic [2:0] bit_cnt;
  logic       rx_byte_valid;
  logic [7:0] rx_byte;

  // Before the first SCK rising edge of a byte, MISO reflects live tx_next[7] so even
  // 15 MHz SPI (clk/4) sees zero 2-FF turnaround lag!
  assign host_miso = cs_active ? (tx_load_pend ? tx_next[7] : tx_shift[7]) : 1'b0;

  // Command FSM state
  logic [7:0]  cmd;
  logic [15:0] byte_idx;
  logic [10:0] mem_addr;
  logic [7:0]  imem_lo_buf;
  logic [7:0]  io_port_buf;

  // Pending DMEM request registers (held until dmem_ack)
  logic        pend_q_push;
  logic        pend_q_pop;
  logic        pend_raw_req;
  logic        pend_raw_we;
  logic [2:0]  pend_q_sel;
  logic [10:0] pend_raw_addr;
  logic [7:0]  pend_wdata;
  logic        dmem_rd_capture;
  logic        imem_rd_d1;
  logic        imem_rd_hi_pend;
  logic [7:0]  imem_hi_cached;

  assign dmem_q_push   = pend_q_push;
  assign dmem_q_pop    = pend_q_pop;
  assign dmem_q_sel    = pend_q_sel;
  assign dmem_raw_req  = pend_raw_req;
  assign dmem_raw_we   = pend_raw_we;
  assign dmem_raw_addr = pend_raw_addr;
  assign dmem_wdata    = pend_wdata;

  // Combinational IMEM read/write for zero-extra-cycle turnaround (works up to 15 MHz SPI!)
  wire imem_wr_fire = rx_byte_valid && cs_active && (byte_idx >= 16'd4) && !byte_idx[0] &&
                      (cmd == flex_pkg::CMD_WRITE_IMEM) && !core_run;
  wire imem_rd_fire = rx_byte_valid && cs_active && (byte_idx >= 16'd3) && !imem_rd_hi_pend &&
                      (cmd == flex_pkg::CMD_READ_IMEM) && !core_run;

  assign imem_en    = imem_wr_fire || imem_rd_fire;
  assign imem_we    = imem_wr_fire;
  assign imem_be    = imem_wr_fire ? 2'b11 : 2'b00;
  assign imem_addr  = mem_addr[9:0];
  assign imem_wdata = {rx_byte, imem_lo_buf};

  wire [7:0] status_byte = {
    core_halted,
    core_run && !core_halted,
    core_missed,
    irq_active,
    q1_ne,
    !q0_full,
    2'b00
  };

  always_ff @(posedge clk or negedge rst_n) begin
    if (!rst_n) begin
      rx_shift        <= 7'd0;
      tx_shift        <= 8'd0;
      tx_next         <= 8'd0;
      tx_load_pend    <= 1'b1;
      bit_cnt         <= 3'd0;
      rx_byte_valid   <= 1'b0;
      rx_byte         <= 8'd0;
      cmd             <= 8'd0;
      byte_idx        <= 16'd0;
      mem_addr        <= 11'd0;
      imem_lo_buf     <= 8'd0;
      io_port_buf     <= 8'd0;
      core_run        <= 1'b0;
      core_soft_rst   <= 1'b0;
      irq_clr_pulse   <= 1'b0;
      pend_q_push     <= 1'b0;
      pend_q_pop      <= 1'b0;
      pend_raw_req    <= 1'b0;
      pend_raw_we     <= 1'b0;
      pend_q_sel      <= 3'd0;
      pend_raw_addr   <= 11'd0;
      pend_wdata      <= 8'd0;
      dmem_rd_capture <= 1'b0;
      imem_rd_d1      <= 1'b0;
      imem_rd_hi_pend <= 1'b0;
      imem_hi_cached  <= 8'd0;
      dbg_io_we       <= 1'b0;
      dbg_io_re       <= 1'b0;
      dbg_io_addr     <= 8'd0;
      dbg_io_wdata    <= 8'd0;
    end else begin
      // Default single-cycle strobes
      rx_byte_valid   <= 1'b0;
      irq_clr_pulse   <= 1'b0;
      dbg_io_we       <= 1'b0;
      dbg_io_re       <= 1'b0;

      // Capture 1-cycle registered SRAM readbacks
      if (dmem_rd_capture) begin
        tx_next         <= dmem_rdata;
        dmem_rd_capture <= 1'b0;
      end
      imem_rd_d1 <= imem_rd_fire;
      if (imem_rd_d1) begin
        tx_next        <= imem_rdata[7:0];
        imem_hi_cached <= imem_rdata[15:8];
      end
      if (dbg_io_re) begin
        tx_next <= dbg_io_rdata;
      end

      // Clear pending DMEM request on ack
      if (dmem_ack) begin
        if (pend_q_pop || (pend_raw_req && !pend_raw_we)) begin
          dmem_rd_capture <= 1'b1;
        end
        pend_q_push  <= 1'b0;
        pend_q_pop   <= 1'b0;
        pend_raw_req <= 1'b0;
      end

      // SPI bit engine (shifts on sck_rise — 2 sync cycles after host sampled — so MISO
      // has full setup/hold margin at every SPI rate from DC up to 15 MHz = clk/4!)
      if (!cs_active) begin
        bit_cnt         <= 3'd0;
        byte_idx        <= 16'd0;
        tx_shift        <= 8'd0;
        tx_next         <= 8'd0;
        tx_load_pend    <= 1'b1;
        imem_rd_hi_pend <= 1'b0;
      end else if (sck_rise) begin
        rx_shift <= {rx_shift[5:0], mosi_bit};
        if (bit_cnt == 3'd0) begin
          // Host sampled tx_next[7] on this rising edge; shift remaining 7 bits!
          tx_shift     <= {tx_next[6:0], 1'b0};
          tx_load_pend <= 1'b0;
        end else begin
          tx_shift <= {tx_shift[6:0], 1'b0};
        end

        if (bit_cnt == 3'd7) begin
          rx_byte_valid <= 1'b1;
          rx_byte       <= {rx_shift[6:0], mosi_bit};
          bit_cnt       <= 3'd0;
          tx_load_pend  <= 1'b1;
        end else begin
          bit_cnt <= bit_cnt + 3'd1;
        end
      end

      // Command / Payload byte processor (fires 1 cycle after 8th rising edge —
      // at least 2 cycles before the falling edge that loads tx_shift, even at 15 MHz!)
      if (rx_byte_valid && cs_active) begin
        byte_idx <= byte_idx + 16'd1;

        if (byte_idx == 16'd0) begin
          cmd <= rx_byte;
          case (rx_byte)
            flex_pkg::CMD_GET_ID:      tx_next <= 8'h46; // 'F'
            flex_pkg::CMD_GET_STATUS:  tx_next <= status_byte;
            flex_pkg::CMD_GET_QCOUNTS: tx_next <= q_count_flat[7:0];
            default:                   tx_next <= 8'd0;
          endcase
        end else begin
          // Subsequent bytes of active command
          case (cmd)
            flex_pkg::CMD_GET_ID: begin
              case (byte_idx)
                16'd1: tx_next <= 8'h50; // 'P'
                16'd2: tx_next <= 8'h53; // 'S'
                16'd3: tx_next <= 8'h4D; // 'M'
                default: tx_next <= 8'h00;
              endcase
            end

            flex_pkg::CMD_GET_STATUS: begin
              case (byte_idx)
                16'd1: tx_next <= core_pc[7:0];
                16'd2: tx_next <= {6'd0, core_pc[9:8]};
                16'd3: tx_next <= q_count_flat[7:0];
                16'd4: tx_next <= q_count_flat[15:8];
                default: tx_next <= 8'd0;
              endcase
            end

            flex_pkg::CMD_SET_CTRL: begin
              if (byte_idx == 16'd1) begin
                core_run      <= rx_byte[0];
                core_soft_rst <= rx_byte[1];
                irq_clr_pulse <= rx_byte[2];
              end
            end

            flex_pkg::CMD_WRITE_IMEM: begin
              if (byte_idx == 16'd1) begin
                mem_addr[7:0] <= rx_byte;
              end else if (byte_idx == 16'd2) begin
                mem_addr[10:8] <= {1'b0, rx_byte[1:0]};
              end else if (!byte_idx[0]) begin
                // byte_idx = 4, 6, 8... -> high byte committed combinationally via imem_wr_fire
                mem_addr   <= mem_addr + 11'd1;
              end else begin
                // byte_idx = 3, 5, 7... -> latch low byte
                imem_lo_buf <= rx_byte;
              end
            end

            flex_pkg::CMD_READ_IMEM: begin
              if (byte_idx == 16'd1) begin
                mem_addr[7:0] <= rx_byte;
              end else if (byte_idx == 16'd2) begin
                mem_addr[10:8]  <= {1'b0, rx_byte[1:0]};
                imem_rd_hi_pend <= 1'b0;
              end else if (byte_idx >= 16'd3) begin
                if (imem_rd_hi_pend) begin
                  tx_next         <= imem_hi_cached;
                  imem_rd_hi_pend <= 1'b0;
                  mem_addr        <= mem_addr + 11'd1;
                end else begin
                  imem_rd_hi_pend <= 1'b1;
                end
              end
            end

            flex_pkg::CMD_GET_QCOUNTS: begin
              if (byte_idx <= 16'd7) tx_next <= q_count_flat[byte_idx[2:0]*8 +: 8];
              else                   tx_next <= 8'd0;
            end

            flex_pkg::CMD_WRITE_DMEM: begin
              if (byte_idx == 16'd1) begin
                mem_addr[7:0] <= rx_byte;
              end else if (byte_idx == 16'd2) begin
                mem_addr[10:8] <= rx_byte[2:0];
              end else begin
                pend_raw_req  <= 1'b1;
                pend_raw_we   <= 1'b1;
                pend_raw_addr <= mem_addr;
                pend_wdata    <= rx_byte;
                mem_addr      <= mem_addr + 11'd1;
              end
            end

            flex_pkg::CMD_READ_DMEM: begin
              if (byte_idx == 16'd1) begin
                mem_addr[7:0] <= rx_byte;
              end else if (byte_idx == 16'd2) begin
                mem_addr[10:8] <= rx_byte[2:0];
                tx_next        <= 8'd0;
              end else begin
                // byte_idx=3 (dummy byte completes) -> fetch mem_addr[0] for byte 4!
                pend_raw_req  <= 1'b1;
                pend_raw_we   <= 1'b0;
                pend_raw_addr <= mem_addr;
                mem_addr      <= mem_addr + 11'd1;
              end
            end

            flex_pkg::CMD_WRITE_IO: begin
              if (byte_idx == 16'd1) begin
                io_port_buf <= rx_byte;
              end else if (byte_idx == 16'd2) begin
                dbg_io_we    <= !core_run;
                dbg_io_addr  <= io_port_buf;
                dbg_io_wdata <= rx_byte;
              end
            end

            flex_pkg::CMD_READ_IO: begin
              if (byte_idx == 16'd1) begin
                io_port_buf <= rx_byte;
                dbg_io_re   <= !core_run;
                dbg_io_addr <= rx_byte;
              end
            end

            default: begin
              if ((cmd & 8'hF8) == flex_pkg::CMD_PUSH_Q_BASE) begin
                pend_q_push <= 1'b1;
                pend_q_sel  <= cmd[2:0];
                pend_wdata  <= rx_byte;
              end else if ((cmd & 8'hF8) == flex_pkg::CMD_POP_Q_BASE) begin
                // Prefetch next queue byte while current byte shifts out!
                pend_q_pop <= 1'b1;
                pend_q_sel <= cmd[2:0];
              end
            end
          endcase
        end
      end
    end
  end
endmodule

`default_nettype wire
