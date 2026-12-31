/*
 * Copyright (c) 2026 segfault610
 * SPDX-License-Identifier: Apache-2.0
 *
 * Shared Parameterized Bit-Assist Unit (BITASSIST, ports 0xA0..0xBF):
 *   1. Configurable CRC Engine (1..32-bit arbitrary polynomial, MSB/LSB, XOR-out):
 *      - Inline 1-bit/shift auto-tap from selected TX or RX shifter
 *      - Direct byte-feed (4 bits/cycle -> completes in 2 cycles = 1 PSM-16 instruction!)
 *      - Direct 1-bit feed (1 cycle)
 *   2. Configurable Bit-Stuffer / Destuffer (CAN N=5 both-pol, USB N=6 ones-only)
 *   3. Line Codec: Bypass, NRZI (USB), IEEE 802.3 Manchester (10BASE-T Ethernet), Diff/Inv
 *   4. USB Differential SE0 Force & SE0 Detect
 */
`default_nettype none

module flex_bitassist (
    input  wire logic        clk,
    input  wire logic        rst_n,
    input  wire logic        soft_rst,

    // Register interface (local offset 0x00..0x1F = 0xA0..0xBF)
    input  wire logic        reg_we,
    input  wire logic [4:0]  reg_addr,
    input  wire logic [7:0]  reg_wdata,
    output logic [7:0]       reg_rdata,

    // Shifter taps
    input  wire logic [3:0]  sh_tx_out,
    input  wire logic [3:0]  sh_tx_shift,
    input  wire logic [3:0]  sh_rx_shift,
    input  wire logic [3:0]  sh_rx_bit,
    input  wire logic [3:0]  tm_shift_rise, // optional half-bit tick for TX Manchester
    input  wire logic [3:0]  tm_shift_fall,

    // Pin inputs for RX codec & USB SE0 detection
    input  wire logic [12:0] pin_in,
    input  wire logic [12:0] pin_rise,
    input  wire logic [12:0] pin_fall,

    // Outputs to Shifters and Pin Matrix
    output logic [3:0]       assist_tx_stall, // per-shifter stall during bit-stuff insert
    output logic [3:0]       assist_rx_en,    // per-shifter RX override enable
    output logic             assist_rx_bit,   // decoded RX bit
    output logic             assist_rx_valid, // 1-cycle decoded RX bit strobe
    output logic             assist_tx_p,     // coded TX output (D+ / Manchester / CAN TX)
    output logic             assist_tx_n,     // coded TX complement (D-, supports SE0!)
    output logic             assist_ev        // event flag (SE0 / stuff error / manch error)
);

  // Registers
  logic [7:0]  reg_route;    // [1:0] tx_sh, [2] tx_en, [4:3] rx_sh, [5] rx_en, [7:6] line_mode
  logic [7:0]  reg_stuff;    // [2:0] stuff_n, [3] ones_only, [4] force_se0, [5] nrzi_init, [6] manch_pol
  logic [7:0]  reg_crc_cfg;  // [4:0] width_m1, [5] lsb_first, [6] xor_out, [7] auto_tap
  logic [7:0]  reg_crc_ctl;  // [0] tap_rx, [3] enable_auto
  logic [31:0] crc_poly;
  logic [31:0] crc_state;
  logic [7:0]  reg_rx_pin;   // [3:0] pin_p, [7:4] pin_n
  logic [7:0]  reg_manch_div;// half-bit cycles for Manchester TX/RX (e.g. 3 for 10BASE-T @ 60MHz)

  wire [1:0] tx_sh     = reg_route[1:0];
  wire       tx_en     = reg_route[2];
  wire [1:0] rx_sh     = reg_route[4:3];
  wire       rx_en     = reg_route[5];
  wire [1:0] line_mode = reg_route[7:6]; // 0=Bypass, 1=NRZI, 2=Manchester, 3=Diff

  wire [2:0] stuff_n   = reg_stuff[2:0];
  wire       ones_only = reg_stuff[3];
  wire       force_se0 = reg_stuff[4];
  wire       manch_pol = reg_stuff[6];

  wire       crc_lsb   = reg_crc_cfg[5];
  wire       crc_xout  = reg_crc_cfg[6];
  wire       crc_auto  = reg_crc_cfg[7] || reg_crc_ctl[3];

  // Pre-decoded CRC masks registered on BA_CRC_CFG write (eliminates 32-bit adder/shifter from critical path!)
  logic [31:0] crc_mask_r;
  logic [31:0] crc_msb_oh_r; // 1-hot bit at position wm1 for fast MSB-first feedback

  // ==========================================================================
  // 1. Configurable 1..32-Bit CRC Engine (Single Shared 4-bit/cycle Unit!)
  // ==========================================================================
  function automatic logic [31:0] crc_step1_fast(
      input logic [31:0] st,
      input logic        din,
      input logic [31:0] poly,
      input logic [31:0] msb_oh,
      input logic        lsb_mode
  );
    logic fb;
    if (lsb_mode) begin
      fb = st[0] ^ din;
      crc_step1_fast = {1'b0, st[31:1]} ^ (fb ? poly : 32'd0);
    end else begin
      fb = (|(st & msb_oh)) ^ din;
      crc_step1_fast = {st[30:0], 1'b0} ^ (fb ? poly : 32'd0);
    end
  endfunction

  function automatic logic [31:0] crc_step4_fast(
      input logic [31:0] st,
      input logic [3:0]  nib,
      input logic [31:0] poly,
      input logic [31:0] msb_oh,
      input logic [31:0] mask_v,
      input logic        lsb_mode
  );
    logic [31:0] s;
    s = st;
    if (lsb_mode) begin
      s = crc_step1_fast(s, nib[0], poly, msb_oh, 1'b1);
      s = crc_step1_fast(s, nib[1], poly, msb_oh, 1'b1);
      s = crc_step1_fast(s, nib[2], poly, msb_oh, 1'b1);
      s = crc_step1_fast(s, nib[3], poly, msb_oh, 1'b1);
    end else begin
      s = crc_step1_fast(s, nib[3], poly, msb_oh, 1'b0);
      s = crc_step1_fast(s, nib[2], poly, msb_oh, 1'b0);
      s = crc_step1_fast(s, nib[1], poly, msb_oh, 1'b0);
      s = crc_step1_fast(s, nib[0], poly, msb_oh, 1'b0);
    end
    crc_step4_fast = s & mask_v;
  endfunction

  logic [1:0] crc_phase;    // 2=nibble1 pending, 1=nibble2 pending, 0=idle
  logic [7:0] crc_in_byte;  // Registered input byte breaks IMEM -> io_wdata -> CRC4 critical path!

  // Single shared combinational CRC-4 datapath driven strictly from registered state!
  wire [3:0]  crc_nib_in  = (crc_phase == 2'd2) ? (crc_lsb ? crc_in_byte[3:0] : crc_in_byte[7:4])
                                                : (crc_lsb ? crc_in_byte[7:4] : crc_in_byte[3:0]);
  wire [31:0] crc_next4   = crc_step4_fast(crc_state, crc_nib_in, crc_poly, crc_msb_oh_r, crc_mask_r, crc_lsb);

  // Auto-tap / 1-bit feed shared CRC-1 unit
  wire tap_tx_strobe = crc_auto && !reg_crc_ctl[0] && tx_en && sh_tx_shift[tx_sh];
  wire tap_rx_strobe = crc_auto &&  reg_crc_ctl[0] && rx_en && sh_rx_shift[rx_sh];
  wire tap_bit       = reg_crc_ctl[0] ? sh_rx_bit[rx_sh] : sh_tx_out[tx_sh];
  wire crc_bit_in    = (reg_we && reg_addr == 5'h0D) ? reg_wdata[0] : tap_bit;
  wire [31:0] crc_next1 = crc_step1_fast(crc_state, crc_bit_in, crc_poly, crc_msb_oh_r, crc_lsb) & crc_mask_r;

  wire [31:0] crc_read = crc_xout ? ((~crc_state) & crc_mask_r) : (crc_state & crc_mask_r);

  // ==========================================================================
  // 2. Inline TX Bit-Stuffer + NRZI / Manchester Encoder
  // ==========================================================================
  logic [2:0] tx_run_cnt;
  logic       tx_last_bit;
  logic       tx_stuff_active;
  logic       tx_nrzi_level;
  logic       tx_cur_data;
  logic       tx_manch_half;
  logic [7:0] tx_manch_cnt;

  wire raw_tx_bit = sh_tx_out[tx_sh];
  wire raw_tx_adv = sh_tx_shift[tx_sh];

  // Per-shifter stall output
  always_comb begin
    assist_tx_stall = 4'b0000;
    if (tx_en && (stuff_n != 3'd0) && tx_stuff_active) begin
      assist_tx_stall[tx_sh] = 1'b1;
    end
  end

  // Coded TX output mux
  logic coded_tx_bit;
  always_comb begin
    case (line_mode)
      2'd0: coded_tx_bit = tx_cur_data;
      2'd1: coded_tx_bit = tx_nrzi_level;
      2'd2: coded_tx_bit = tx_cur_data ^ tx_manch_half ^ manch_pol;
      2'd3: coded_tx_bit = tx_cur_data;
    endcase
  end

  assign assist_tx_p = force_se0 ? 1'b0 : coded_tx_bit;
  assign assist_tx_n = force_se0 ? 1'b0 : !coded_tx_bit;

  // ==========================================================================
  // 3. Inline RX Manchester / NRZI Decoder + Bit-Destuffer + USB SE0 Detect
  // ==========================================================================
  wire [3:0] rx_pin_p = reg_rx_pin[3:0];
  wire [3:0] rx_pin_n = reg_rx_pin[7:4];

  wire rx_in_p    = (rx_pin_p <= 4'd12) ? pin_in[rx_pin_p]   : 1'b1;
  wire rx_in_n    = (rx_pin_n <= 4'd12) ? pin_in[rx_pin_n]   : 1'b0;
  wire rx_rise_p  = (rx_pin_p <= 4'd12) ? pin_rise[rx_pin_p] : 1'b0;
  wire rx_fall_p  = (rx_pin_p <= 4'd12) ? pin_fall[rx_pin_p] : 1'b0;
  wire rx_edge_p  = rx_rise_p || rx_fall_p;
  wire se0_detect = !rx_in_p && !rx_in_n;

  logic       rx_nrzi_prev;
  logic [2:0] rx_run_cnt;
  logic       rx_last_bit;
  logic       rx_drop_next;
  logic [7:0] rx_manch_cnt;
  logic       stuff_err_r;
  logic       manch_err_r;

  always_comb begin
    assist_rx_en = 4'b0000;
    if (rx_en && (line_mode == 2'd2 || stuff_n != 3'd0 || line_mode == 2'd1)) begin
      assist_rx_en[rx_sh] = 1'b1;
    end
  end

  assign assist_ev = stuff_err_r || manch_err_r || (rx_en && se0_detect);

  // Readback mux
  always_comb begin
    case (reg_addr)
      5'h00: reg_rdata = reg_route;
      5'h01: reg_rdata = reg_stuff;
      5'h02: reg_rdata = reg_crc_cfg;
      5'h03: reg_rdata = reg_crc_ctl;
      5'h04: reg_rdata = crc_poly[7:0];
      5'h05: reg_rdata = crc_poly[15:8];
      5'h06: reg_rdata = crc_poly[23:16];
      5'h07: reg_rdata = crc_poly[31:24];
      5'h08: reg_rdata = crc_read[7:0];
      5'h09: reg_rdata = crc_read[15:8];
      5'h0A: reg_rdata = crc_read[23:16];
      5'h0B: reg_rdata = crc_read[31:24];
      5'h0E: reg_rdata = reg_rx_pin;
      5'h0F: reg_rdata = {2'b0, assist_rx_valid, (crc_phase != 2'd0), tx_stuff_active, se0_detect, manch_err_r, stuff_err_r};
      5'h10: reg_rdata = reg_manch_div;
      default: reg_rdata = 8'd0;
    endcase
  end

  // Helper: sample trigger for non-Manchester RX (uses selected RX shifter's timer rising edge)
  wire rx_sample_tick = tm_shift_rise[rx_sh];
  // Silence unused tm_shift_fall warning cleanly
  wire _unused_tm_fall = |tm_shift_fall;

  wire codec_rst = reg_we && (reg_addr == 5'h01) && reg_wdata[7];

  always_ff @(posedge clk or negedge rst_n) begin
    if (!rst_n) begin
      reg_route       <= 8'd0;
      reg_stuff       <= 8'h20; // nrzi_init=1
      reg_crc_cfg     <= 8'd0;
      reg_crc_ctl     <= 8'd0;
      crc_poly        <= 32'hEDB8_8320;
      crc_state       <= 32'hFFFF_FFFF;
      crc_mask_r      <= 32'hFFFF_FFFF;
      crc_msb_oh_r    <= 32'h8000_0000;
      reg_rx_pin      <= 8'd0;
      reg_manch_div   <= 8'd3; // default 10BASE-T half-bit = 3 cycles @ 60 MHz
      crc_phase       <= 2'd0;
      crc_in_byte     <= 8'd0;
      tx_run_cnt      <= 3'd0;
      tx_last_bit     <= 1'b1;
      tx_stuff_active <= 1'b0;
      tx_nrzi_level   <= 1'b1;
      tx_cur_data     <= 1'b1;
      tx_manch_half   <= 1'b0;
      tx_manch_cnt    <= 8'd0;
      rx_nrzi_prev    <= 1'b1;
      rx_run_cnt      <= 3'd0;
      rx_last_bit     <= 1'b1;
      rx_drop_next    <= 1'b0;
      rx_manch_cnt    <= 8'd0;
      stuff_err_r     <= 1'b0;
      manch_err_r     <= 1'b0;
      assist_rx_bit   <= 1'b0;
      assist_rx_valid <= 1'b0;
    end else if (soft_rst) begin
      reg_route       <= 8'd0;
      reg_stuff       <= 8'h20;
      reg_crc_cfg     <= 8'd0;
      reg_crc_ctl     <= 8'd0;
      crc_poly        <= 32'hEDB8_8320;
      crc_state       <= 32'hFFFF_FFFF;
      crc_mask_r      <= 32'hFFFF_FFFF;
      crc_msb_oh_r    <= 32'h8000_0000;
      reg_rx_pin      <= 8'd0;
      reg_manch_div   <= 8'd3;
      crc_phase       <= 2'd0;
      crc_in_byte     <= 8'd0;
      tx_run_cnt      <= 3'd0;
      tx_last_bit     <= 1'b1;
      tx_stuff_active <= 1'b0;
      tx_nrzi_level   <= 1'b1;
      tx_cur_data     <= 1'b1;
      tx_manch_half   <= 1'b0;
      tx_manch_cnt    <= 8'd0;
      rx_nrzi_prev    <= 1'b1;
      rx_run_cnt      <= 3'd0;
      rx_last_bit     <= 1'b1;
      rx_drop_next    <= 1'b0;
      rx_manch_cnt    <= 8'd0;
      stuff_err_r     <= 1'b0;
      manch_err_r     <= 1'b0;
      assist_rx_bit   <= 1'b0;
      assist_rx_valid <= 1'b0;
    end else begin
      assist_rx_valid <= 1'b0;

      // Pipelined 2-cycle 4-bit/cycle byte CRC (runs strictly off registered crc_in_byte!)
      if (crc_phase != 2'd0) begin
        crc_state <= crc_next4;
        crc_phase <= crc_phase - 2'd1;
      end else if (tap_tx_strobe || tap_rx_strobe) begin
        crc_state <= crc_next1;
      end

      // Register writes
      if (reg_we) begin
        case (reg_addr)
          5'h00: reg_route       <= reg_wdata;
          5'h01: reg_stuff       <= {1'b0, reg_wdata[6:0]};
          5'h02: begin
            reg_crc_cfg  <= reg_wdata;
            crc_msb_oh_r <= 32'd1 << reg_wdata[4:0];
            crc_mask_r   <= (reg_wdata[4:0] == 5'd31) ? 32'hFFFF_FFFF : ((32'd1 << (reg_wdata[4:0] + 5'd1)) - 32'd1);
          end
          5'h03: begin
            reg_crc_ctl <= reg_wdata;
            if (reg_wdata[1]) crc_state <= crc_mask_r;
            if (reg_wdata[2]) crc_state <= 32'd0;
          end
          5'h04: crc_poly[7:0]   <= reg_wdata;
          5'h05: crc_poly[15:8]  <= reg_wdata;
          5'h06: crc_poly[23:16] <= reg_wdata;
          5'h07: crc_poly[31:24] <= reg_wdata;
          5'h08: crc_state[7:0]  <= reg_wdata;
          5'h09: crc_state[15:8] <= reg_wdata;
          5'h0A: crc_state[23:16]<= reg_wdata;
          5'h0B: crc_state[31:24]<= reg_wdata;
          5'h0C: begin
            // BA_CRC_FEED_BYTE: register byte immediately (supports back-to-back 2-cycle pitch!)
            crc_in_byte <= reg_wdata;
            crc_phase   <= 2'd2;
          end
          5'h0D: crc_state       <= crc_next1;
          5'h0E: reg_rx_pin      <= reg_wdata;
          5'h0F: begin
            if (reg_wdata[0]) stuff_err_r <= 1'b0;
            if (reg_wdata[1]) manch_err_r <= 1'b0;
          end
          5'h10: reg_manch_div   <= reg_wdata;
          default: ;
        endcase
      end

      // Codec soft reset
      if (codec_rst) begin
        tx_run_cnt      <= 3'd0;
        tx_last_bit     <= 1'b1;
        tx_stuff_active <= 1'b0;
        tx_nrzi_level   <= reg_wdata[5];
        tx_cur_data     <= 1'b1;
        tx_manch_half   <= 1'b0;
        tx_manch_cnt    <= 8'd0;
        rx_nrzi_prev    <= reg_wdata[5];
        rx_run_cnt      <= 3'd0;
        rx_last_bit     <= 1'b1;
        rx_drop_next    <= 1'b0;
        rx_manch_cnt    <= 8'd0;
        stuff_err_r     <= 1'b0;
        manch_err_r     <= 1'b0;
      end else begin
        // ---- TX Path: Bit-Stuffer + NRZI + Manchester ----
        if (tx_en) begin
          if (line_mode == 2'd2) begin
            // Manchester TX: reset half-bit phase on every new shifter bit, flip after reg_manch_div cycles
            if (raw_tx_adv) begin
              tx_cur_data   <= raw_tx_bit;
              tx_manch_half <= 1'b0;
              tx_manch_cnt  <= (reg_manch_div > 8'd1) ? (reg_manch_div - 8'd1) : 8'd0;
            end else if (tx_manch_cnt != 8'd0) begin
              tx_manch_cnt <= tx_manch_cnt - 8'd1;
            end else if (!tx_manch_half) begin
              tx_manch_half <= 1'b1;
            end
          end else if (raw_tx_adv) begin
            // Bypass / NRZI / Bit-Stuffing TX
            if (tx_stuff_active) begin
              // Emit complement stuff bit now, release stall
              logic stuff_bit;
              stuff_bit       = ones_only ? 1'b0 : !tx_last_bit;
              tx_cur_data     <= stuff_bit;
              tx_last_bit     <= stuff_bit;
              tx_run_cnt      <= ones_only ? 3'd0 : 3'd1;
              tx_stuff_active <= 1'b0;
              if (line_mode == 2'd1 && !stuff_bit) tx_nrzi_level <= !tx_nrzi_level;
            end else begin
              tx_cur_data <= raw_tx_bit;
              if (line_mode == 2'd1 && !raw_tx_bit) tx_nrzi_level <= !tx_nrzi_level;

              if (stuff_n != 3'd0) begin
                if (ones_only) begin
                  if (raw_tx_bit) begin
                    if (tx_run_cnt + 3'd1 >= stuff_n) begin
                      tx_stuff_active <= 1'b1;
                      tx_run_cnt      <= 3'd0;
                    end else begin
                      tx_run_cnt <= tx_run_cnt + 3'd1;
                    end
                  end else begin
                    tx_run_cnt <= 3'd0;
                  end
                end else begin
                  if (raw_tx_bit == tx_last_bit) begin
                    if (tx_run_cnt + 3'd1 >= stuff_n) begin
                      tx_stuff_active <= 1'b1;
                      tx_run_cnt      <= 3'd0;
                    end else begin
                      tx_run_cnt <= tx_run_cnt + 3'd1;
                    end
                  end else begin
                    tx_run_cnt <= 3'd1;
                  end
                end
                tx_last_bit <= raw_tx_bit;
              end
            end
          end
        end

        // ---- RX Path: Manchester / NRZI + Bit-Destuffer ----
        if (rx_en) begin
          if (line_mode == 2'd2) begin
            // Manchester RX: lock onto mid-bit transitions, holdoff for 1.5*half_bit to ignore boundary edges!
            if (rx_manch_cnt != 8'd0) begin
              rx_manch_cnt <= rx_manch_cnt - 8'd1;
            end else if (rx_edge_p) begin
              // Mid-bit transition detected!
              // IEEE 802.3: rising mid-bit = 1, falling mid-bit = 0 (XOR manch_pol)
              assist_rx_bit   <= rx_rise_p ^ manch_pol;
              assist_rx_valid <= 1'b1;
              // Holdoff = 1.5 * half_bit (~4 cycles when half_bit=3 for 10BASE-T @ 60MHz)
              rx_manch_cnt    <= reg_manch_div + {1'b0, reg_manch_div[7:1]};
            end
          end else if (rx_sample_tick) begin
            logic dec_bit;
            if (line_mode == 2'd1) begin
              // NRZI decode: no transition = 1, transition = 0
              dec_bit      = (rx_in_p == rx_nrzi_prev);
              rx_nrzi_prev <= rx_in_p;
            end else begin
              dec_bit = rx_in_p;
            end

            if (stuff_n != 3'd0) begin
              if (rx_drop_next) begin
                // Destuff expected complement bit
                logic exp_stuff;
                exp_stuff = ones_only ? 1'b0 : !rx_last_bit;
                if (dec_bit != exp_stuff) stuff_err_r <= 1'b1;
                rx_drop_next <= 1'b0;
                rx_run_cnt   <= ones_only ? 3'd0 : 3'd1;
                rx_last_bit  <= dec_bit;
              end else begin
                assist_rx_bit   <= dec_bit;
                assist_rx_valid <= 1'b1;
                if (ones_only) begin
                  if (dec_bit) begin
                    if (rx_run_cnt + 3'd1 >= stuff_n) begin
                      rx_drop_next <= 1'b1;
                      rx_run_cnt   <= 3'd0;
                    end else begin
                      rx_run_cnt <= rx_run_cnt + 3'd1;
                    end
                  end else begin
                    rx_run_cnt <= 3'd0;
                  end
                end else begin
                  if (dec_bit == rx_last_bit) begin
                    if (rx_run_cnt + 3'd1 >= stuff_n) begin
                      rx_drop_next <= 1'b1;
                      rx_run_cnt   <= 3'd0;
                    end else begin
                      rx_run_cnt <= rx_run_cnt + 3'd1;
                    end
                  end else begin
                    rx_run_cnt <= 3'd1;
                  end
                end
                rx_last_bit <= dec_bit;
              end
            end else begin
              assist_rx_bit   <= dec_bit;
              assist_rx_valid <= 1'b1;
            end
          end
        end
      end
    end
  end
endmodule

`default_nettype wire
