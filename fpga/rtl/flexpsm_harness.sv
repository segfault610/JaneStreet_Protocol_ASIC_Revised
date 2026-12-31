// Chameleon96 Cyclone V FPGA Test Harness for FlexPSM (60 MHz via PLL).
// Wraps the UNCHANGED ASIC top module tt_um_segfault610_flexpsm with an
// Avalon-MM slave on the HPS Lightweight Bridge (0xFF230000):
//
//   word 0 (R)   0x4650534D ("FPSM"), proves the right image is loaded
//   word 1 (R)   32-bit free-running cycle counter (measures exact 60 MHz clock)
//   word 2 (R/W) Host SPI byte engine (SCK = clk/4 = 15 MHz Mode 0); R: [8]=busy, [7:0]=rx
//   word 3 (R/W) [0]=CS_n, [1]=hold_reset, [7:4]=tie pairs (P0-1,P2-3,P4-5,P6-7), [12:8]=P8..P12
//   word 4 (R/W) [7:0]=ext drive enable on P0..P7, [15:8]=ext drive level
//   word 5 (R)   [7:0]=uo_out, [15:8]=uio bus wires, [23:16]=uio_oe
//   word 6 (R)   32-bit P0 wire transition counter (proves live wire-speed toggling)
//   word 7 (R)   32-bit SE0 (P0==0 && P1==0) cycle counter (proves live USB EOP on hardware!)
`default_nettype none

module flexpsm_harness (
    input  wire logic        clk,
    input  wire logic        reset,
    input  wire logic [2:0]  avs_address,
    input  wire logic        avs_write,
    input  wire logic [31:0] avs_writedata,
    input  wire logic        avs_read,
    output logic [31:0]      avs_readdata
);
  logic [31:0] cycles;
  logic [31:0] p0_edges;
  logic [31:0] se0_cycles;
  logic        p0_prev;
  logic [12:0] ctrl;
  logic [15:0] ext;
  logic [7:0]  uo, uio, uio_out, uio_oe;

  // ---- Mode 0 SPI Host Engine: SCK = clk / 4 = 15 MHz @ 60 MHz ----
  logic [7:0] sh;
  logic [5:0] step;  // 32 cycles per byte (4 cycles/bit), 0 = idle
  logic       sck;
  logic       miso;

  always_ff @(posedge clk) begin
    if (reset) begin
      step <= 6'd0;
      sck  <= 1'b0;
      sh   <= 8'd0;
    end else if (step == 6'd0) begin
      if (avs_write && avs_address == 3'd2) begin
        sh   <= avs_writedata[7:0];
        step <= 6'd32;
      end
    end else begin
      step <= step - 6'd1;
      if (step[1:0] == 2'd3) sck <= 1'b1;
      if (step[1:0] == 2'd1) sck <= 1'b0;
      if (step[1:0] == 2'd1) sh  <= {sh[6:0], miso};
    end
  end
  always_ff @(posedge clk) begin
    if (step[1:0] == 2'd3) miso <= uo[0];
  end

  // ---- Avalon-MM Registers & Live Hardware Telemetry ----
  always_ff @(posedge clk) begin
    if (reset) begin
      cycles     <= 32'd0;
      p0_edges   <= 32'd0;
      se0_cycles <= 32'd0;
      p0_prev    <= 1'b1;
      ctrl       <= 13'h1F03; // CS_n=1, reset held, P8..P12=1
      ext        <= 16'd0;
    end else begin
      cycles  <= cycles + 32'd1;
      p0_prev <= uio[0];
      if (uio[0] != p0_prev)            p0_edges   <= p0_edges + 32'd1;
      if (uio[0] == 1'b0 && uio[1] == 1'b0) se0_cycles <= se0_cycles + 32'd1;

      if (avs_write && avs_address == 3'd3) ctrl <= avs_writedata[12:0];
      if (avs_write && avs_address == 3'd4) ext  <= avs_writedata[15:0];
      if (avs_write && avs_address == 3'd6) begin
        p0_edges   <= 32'd0;
        se0_cycles <= 32'd0;
      end
    end

    if (avs_read) begin
      case (avs_address)
        3'd0:    avs_readdata <= 32'h4650534D; // "FPSM"
        3'd1:    avs_readdata <= cycles;
        3'd2:    avs_readdata <= {23'd0, (step != 6'd0), sh};
        3'd3:    avs_readdata <= {19'd0, ctrl};
        3'd4:    avs_readdata <= {16'd0, ext};
        3'd5:    avs_readdata <= {8'd0, uio_oe, uio, uo};
        3'd6:    avs_readdata <= p0_edges;
        3'd7:    avs_readdata <= se0_cycles;
        default: avs_readdata <= 32'd0;
      endcase
    end
  end

  // ---- Physical Wires with Pull-Ups & Programmable Loopback Pair Ties ----
  logic [7:0] pad;
  integer i;
  always_comb begin
    pad = ~(uio_oe & ~uio_out) & ~(ext[7:0] & ~ext[15:8]);
    uio = pad;
    for (i = 0; i < 4; i = i + 1) begin
      if (ctrl[4 + i]) uio[2*i +: 2] = {2{&pad[2*i +: 2]}};
    end
  end

  // ---- Unchanged ASIC Top-Level ----
  tt_um_segfault610_flexpsm u_chip (
      .ui_in  ({ctrl[12:8], sh[7], ctrl[0], sck}),
      .uo_out (uo),
      .uio_in (uio),
      .uio_out(uio_out),
      .uio_oe (uio_oe),
      .ena    (1'b1),
      .clk    (clk),
      .rst_n  (!ctrl[1])
  );
endmodule

`default_nettype wire
