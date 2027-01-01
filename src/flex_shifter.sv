/*
 * Copyright (c) 2026 segfault610
 * SPDX-License-Identifier: Apache-2.0
 *
 * WireFabric Polymorphic 16-Bit Shifter (SH0..SH3):
 *   SMOD[1:0]:
 *     00 = OFF
 *     01 = RX (8/16-bit serial-to-parallel, optional start/stop framing check, 32-bit chaining)
 *     10 = TX (8/16-bit parallel-to-serial, optional auto Start/Stop injection, bit-assist stall)
 *     11 + LUT4_EN=0 = MATCH_CONT (continuous 16-bit masked pattern match for SYNC/SFD/Break)
 *     11 + LUT4_EN=1 = LUT4 (polymorphic 4-input Look-Up Table reusing 16-bit SHIFTBUF!)
 *
 *   Double-buffered with zero-logic bit-reversed register aliases (DATA_REV_LO / DATA_REV_HI).
 */
`default_nettype none

module flex_shifter (
    input  wire logic        clk,
    input  wire logic        rst_n,
    input  wire logic        soft_rst,

    // Register interface (local offset 0x0..0xF)
    input  wire logic        reg_we,
    input  wire logic        reg_re,
    input  wire logic [3:0]  reg_addr,
    input  wire logic [7:0]  reg_wdata,
    output logic [7:0]       reg_rdata,

    // Inputs from Timers, Pins, Chaining, and Bit-Assist
    input  wire logic [3:0]  tm_shift_rise,
    input  wire logic [3:0]  tm_shift_fall,
    input  wire logic [3:0]  tm_load_pulse,
    input  wire logic [3:0]  tm_store_pulse,
    input  wire logic [12:0] pin_in,
    input  wire logic        chain_in,        // from SH(n+1) for 32-bit chaining
    input  wire logic        assist_rx_bit,   // from Bit-Assist RX decoder
    input  wire logic        assist_rx_valid, // strobe from Bit-Assist RX (replaces timer when active)
    input  wire logic        assist_rx_en,    // 1 when Bit-Assist RX drives this shifter
    input  wire logic        assist_tx_stall, // 1 when Bit-Assist TX stuffer inserts a stuff bit

    // Outputs
    output logic             tx_out,          // serial TX bit output (idle 1)
    output logic             tx_shift_pulse,  // 1-cycle strobe whenever TX advances a data bit
    output logic             rx_shift_pulse,  // 1-cycle strobe whenever RX captures a data bit
    output logic             rx_bit_sampled,  // bit sampled on rx_shift_pulse
    output logic             lut4_out,        // combinational LUT4 output
    output logic             buf_loaded,      // TX buffer has data queued (triggers timer!)
    output logic             sh_flag          // Event flag (TX empty / RX full / Match hit)
);

  // Configuration registers
  logic [7:0]  reg_ctl;     // [1:0] SMOD, [2] LUT4_EN, [3] WIDTH16, [5:4] TIMSEL, [6] TIMPOL, [7] LSB_FIRST
  logic [7:0]  reg_cfg;     // [3:0] PINSEL, [5:4] SSTART, [7:6] SSTOP
  logic [15:0] shiftbuf;    // Double buffer (also LUT4 truth table!)
  logic [15:0] shiftreg;    // Live 16-bit shift register
  logic [15:0] match_val;   // Match value (or LUT4 4x4-bit input selectors!)
  logic [15:0] match_mask;  // Match mask (1=compare, 0=ignore)

  wire [1:0] smod       = reg_ctl[1:0];
  wire       lut4_en    = reg_ctl[2];
  wire       width16    = reg_ctl[3];
  wire [1:0] timsel     = reg_ctl[5:4];
  wire       timpol     = reg_ctl[6];
  wire       lsb_first  = reg_ctl[7];

  wire [3:0] pinsel     = reg_cfg[3:0];
  wire [1:0] sstart     = reg_cfg[5:4]; // 2'b10=0, 2'b11=1, 2'b0x=disabled
  wire [1:0] sstop      = reg_cfg[7:6]; // 2'b10=0, 2'b11=1, 2'b0x=disabled

  wire is_rx    = (smod == 2'd1);
  wire is_tx    = (smod == 2'd2);
  wire is_match = (smod == 2'd3) && !lut4_en;
  wire is_lut4  = (smod == 2'd3) &&  lut4_en;

  // Frame state for start/stop handling
  logic        flag_r;
  logic        err_r;
  logic        active_r;
  logic        buf_loaded_r;
  logic        stop_bit_r;
  logic        match_hit_r;
  logic        tx_cur_bit;
  logic [4:0]  bit_cnt;       // counts bits shifted in current TX/RX frame

  // Bit-reversal helper
  function automatic logic [7:0] bitrev8(input logic [7:0] v);
    bitrev8 = {v[0], v[1], v[2], v[3], v[4], v[5], v[6], v[7]};
  endfunction

  // Selected timer pulses
  wire sel_shift_raw = timpol ? tm_shift_fall[timsel] : tm_shift_rise[timsel];
  wire sel_shift     = assist_rx_en ? assist_rx_valid : sel_shift_raw;
  wire sel_load      = tm_load_pulse[timsel];
  wire sel_store     = tm_store_pulse[timsel];

  // Selected serial input bit
  logic serial_in;
  always_comb begin
    if (pinsel <= 4'd12)      serial_in = pin_in[pinsel];
    else if (pinsel == 4'd13) serial_in = chain_in;
    else if (pinsel == 4'd14) serial_in = assist_rx_bit;
    else                      serial_in = 1'b1;
  end

  // ---- Polymorphic LUT4 Mode (zero extra registers!) ----
  function automatic logic pick_lut_in(input logic [3:0] sel, input logic [12:0] p);
    if (sel <= 4'd12) pick_lut_in = p[sel];
    else              pick_lut_in = 1'b0;
  endfunction

  wire [3:0] lut_idx = {
    pick_lut_in(match_val[15:12], pin_in),
    pick_lut_in(match_val[11:8],  pin_in),
    pick_lut_in(match_val[7:4],   pin_in),
    pick_lut_in(match_val[3:0],   pin_in)
  };
  assign lut4_out = is_lut4 ? shiftbuf[lut_idx] : 1'b0;

  assign tx_out     = is_tx ? tx_cur_bit : 1'b1;
  assign buf_loaded = is_tx && buf_loaded_r;
  assign sh_flag    = flag_r;

  // Readback mux
  always_comb begin
    case (reg_addr)
      4'h0: reg_rdata = reg_ctl;
      4'h1: reg_rdata = reg_cfg;
      4'h2: reg_rdata = shiftbuf[7:0];
      4'h3: reg_rdata = shiftbuf[15:8];
      4'h4: reg_rdata = bitrev8(shiftbuf[7:0]);
      4'h5: reg_rdata = bitrev8(shiftbuf[15:8]);
      4'h6: reg_rdata = match_val[7:0];
      4'h7: reg_rdata = match_val[15:8];
      4'h8: reg_rdata = match_mask[7:0];
      4'h9: reg_rdata = match_mask[15:8];
      4'hA: reg_rdata = {2'b0, match_hit_r, buf_loaded_r, stop_bit_r, active_r, err_r, flag_r};
      default: reg_rdata = 8'd0;
    endcase
  end

  wire [4:0] data_bits = width16 ? 5'd16 : 5'd8;

  // Combinational next shift value for RX / MATCH_CONT
  logic [15:0] rx_next;
  always_comb begin
    if (lsb_first) begin
      if (width16) rx_next = {serial_in, shiftreg[15:1]};
      else         rx_next = {8'd0, serial_in, shiftreg[7:1]};
    end else begin
      if (width16) rx_next = {shiftreg[14:0], serial_in};
      else         rx_next = {8'd0, shiftreg[6:0], serial_in};
    end
  end

  wire stat_we      = reg_we && (reg_addr == 4'hA);
  wire sh_soft_rst  = stat_we && reg_wdata[7];
  wire data_lo_we   = reg_we && (reg_addr == 4'h2 || reg_addr == 4'h4);
  wire data_lo_re   = reg_re && (reg_addr == 4'h2 || reg_addr == 4'h4);

  always_ff @(posedge clk or negedge rst_n) begin
    if (!rst_n) begin
      reg_ctl        <= 8'd0;
      reg_cfg        <= 8'd0;
      shiftbuf       <= 16'd0;
      shiftreg       <= 16'd0;
      match_val      <= 16'd0;
      match_mask     <= 16'hFFFF;
      flag_r         <= 1'b0;
      err_r          <= 1'b0;
      active_r       <= 1'b0;
      buf_loaded_r   <= 1'b0;
      stop_bit_r     <= 1'b1;
      match_hit_r    <= 1'b0;
      tx_cur_bit     <= 1'b1;
      bit_cnt        <= 5'd0;
      tx_shift_pulse <= 1'b0;
      rx_shift_pulse <= 1'b0;
      rx_bit_sampled <= 1'b0;
    end else if (soft_rst || sh_soft_rst) begin
      if (soft_rst) begin
        reg_ctl    <= 8'd0;
        reg_cfg    <= 8'd0;
        match_val  <= 16'd0;
        match_mask <= 16'hFFFF;
      end
      shiftbuf       <= 16'd0;
      shiftreg       <= 16'd0;
      flag_r         <= (reg_ctl[1:0] == 2'd2) && !soft_rst; // TX ready after soft reset
      err_r          <= 1'b0;
      active_r       <= 1'b0;
      buf_loaded_r   <= 1'b0;
      stop_bit_r     <= 1'b1;
      match_hit_r    <= 1'b0;
      tx_cur_bit     <= 1'b1;
      bit_cnt        <= 5'd0;
      tx_shift_pulse <= 1'b0;
      rx_shift_pulse <= 1'b0;
      rx_bit_sampled <= 1'b0;
    end else begin
      tx_shift_pulse <= 1'b0;
      rx_shift_pulse <= 1'b0;

      // Register writes
      if (reg_we) begin
        case (reg_addr)
          4'h0: begin
            reg_ctl <= reg_wdata;
            // Entering TX mode sets SH_FLAG=1 immediately (buffer empty & ready for first byte!)
            if (reg_wdata[1:0] == 2'd2) begin
              flag_r       <= 1'b1;
              buf_loaded_r <= 1'b0;
              tx_cur_bit   <= 1'b1;
              active_r     <= 1'b0;
            end else begin
              flag_r       <= 1'b0;
              buf_loaded_r <= 1'b0;
              active_r     <= 1'b0;
            end
          end
          4'h1: reg_cfg           <= reg_wdata;
          4'h2: shiftbuf[7:0]     <= reg_wdata;
          4'h3: shiftbuf[15:8]    <= reg_wdata;
          4'h4: shiftbuf[7:0]     <= bitrev8(reg_wdata);
          4'h5: shiftbuf[15:8]    <= bitrev8(reg_wdata);
          4'h6: match_val[7:0]    <= reg_wdata;
          4'h7: match_val[15:8]   <= reg_wdata;
          4'h8: match_mask[7:0]   <= reg_wdata;
          4'h9: match_mask[15:8]  <= reg_wdata;
          4'hA: begin
            if (reg_wdata[0]) flag_r      <= 1'b0;
            if (reg_wdata[1]) err_r       <= 1'b0;
            if (reg_wdata[5]) match_hit_r <= 1'b0;
          end
          default: ;
        endcase
      end

      // TX buffer write marks buffer loaded & clears SH_FLAG
      if (is_tx && data_lo_we) begin
        buf_loaded_r <= 1'b1;
        flag_r       <= 1'b0;
      end

      // RX buffer read clears SH_FLAG
      if (is_rx && data_lo_re) begin
        flag_r <= 1'b0;
      end

      // ---- TX Mode ----
      if (is_tx) begin
        if (sel_load) begin
          if (buf_loaded_r) begin
            shiftreg     <= shiftbuf;
            buf_loaded_r <= 1'b0;
            flag_r       <= 1'b1; // SHIFTBUF is now empty -> ready for next word!
            active_r     <= 1'b1;
            if (sstart[1]) begin
              // Inject Start bit first; data bits follow on shifts
              tx_cur_bit <= sstart[0];
              bit_cnt    <= 5'd0;
            end else begin
              // Present first data bit immediately (SPI Mode 0 / I2C / raw)
              tx_cur_bit <= lsb_first ? shiftbuf[0] : (width16 ? shiftbuf[15] : shiftbuf[7]);
              bit_cnt    <= 5'd1;
              // Advance shiftreg so next shift presents bit 1
              if (lsb_first) shiftreg <= {1'b0, shiftbuf[15:1]};
              else           shiftreg <= {shiftbuf[14:0], 1'b0};
              tx_shift_pulse <= 1'b1;
            end
          end else begin
            // Underrun
            err_r      <= 1'b1;
            active_r   <= 1'b0;
            tx_cur_bit <= sstop[1] ? sstop[0] : 1'b1;
          end
        end else if (active_r && sel_shift && !assist_tx_stall) begin
          if (bit_cnt < data_bits) begin
            tx_cur_bit     <= lsb_first ? shiftreg[0] : (width16 ? shiftreg[15] : shiftreg[7]);
            tx_shift_pulse <= 1'b1;
            if (lsb_first) shiftreg <= {1'b0, shiftreg[15:1]};
            else           shiftreg <= {shiftreg[14:0], 1'b0};
            bit_cnt <= bit_cnt + 5'd1;
          end else if (sstop[1]) begin
            tx_cur_bit <= sstop[0];
            bit_cnt    <= bit_cnt + 5'd1;
          end else begin
            tx_cur_bit <= 1'b1;
          end
        end

        if (sel_store && !sel_load) begin
          active_r <= 1'b0;
          if (!sstop[1]) tx_cur_bit <= 1'b1;
        end
      end

      // ---- RX Mode ----
      if (is_rx) begin
        if (sel_shift) begin
          rx_bit_sampled <= serial_in;
          if (sstart[1] && bit_cnt == 5'd0) begin
            // Sample & verify Start bit (do not shift into data register)
            if (serial_in != sstart[0]) err_r <= 1'b1;
            bit_cnt <= 5'd1;
          end else if (bit_cnt < (data_bits + {4'd0, sstart[1]})) begin
            // Capture data bit
            shiftreg       <= rx_next;
            rx_shift_pulse <= 1'b1;
            bit_cnt        <= bit_cnt + 5'd1;
            if (sel_store) begin
              // Simultaneous shift & store (e.g., last bit on final clock edge)
              shiftbuf <= rx_next;
              if (flag_r) err_r <= 1'b1; // overrun
              flag_r   <= 1'b1;
              active_r <= 1'b0;
            end
          end else if (sstop[1]) begin
            // Capture & verify Stop / I2C ACK bit!
            stop_bit_r <= serial_in;
            if (serial_in != sstop[0]) err_r <= 1'b1;
            bit_cnt <= bit_cnt + 5'd1;
            if (sel_store) begin
              shiftbuf <= shiftreg;
              if (flag_r) err_r <= 1'b1;
              flag_r   <= 1'b1;
              active_r <= 1'b0;
            end
          end else if (sel_store) begin
            shiftbuf <= shiftreg;
            if (flag_r) err_r <= 1'b1;
            flag_r   <= 1'b1;
            active_r <= 1'b0;
          end
        end else if (sel_store) begin
          shiftbuf <= shiftreg;
          if (flag_r) err_r <= 1'b1;
          flag_r   <= 1'b1;
          active_r <= 1'b0;
        end

        // Apply sel_load AFTER sel_shift/sel_store so continuous back-to-back auto-reload
        // captures the completed byte into shiftbuf AND cleanly resets bit_cnt/shiftreg for next byte!
        if (sel_load) begin
          active_r <= 1'b1;
          bit_cnt  <= 5'd0;
          shiftreg <= 16'd0;
        end
      end

      // ---- MATCH_CONT Mode (Continuous 16-bit masked pattern match) ----
      if (is_match && sel_shift) begin
        shiftreg <= rx_next;
        if (((rx_next ^ match_val) & match_mask) == 16'd0) begin
          match_hit_r <= 1'b1;
          flag_r      <= 1'b1;
          shiftbuf    <= rx_next;
        end
      end
    end
  end
endmodule

`default_nettype wire
