// Standalone FPGA Verification Harness 2: Bit-Assist CRC / Stuff / Line Codec
// Avalon-MM Slave at 0xFF230000 (word offsets 0..7):
//   0 (R)   ID = 0x42415354 ("BAST")
//   1 (R)   32-bit free-running cycle counter
//   2 (W)   REG_WR: [12:8]=reg_addr[4:0], [7:0]=reg_wdata
//   3 (R/W) REG_RD_ADDR: write [4:0] reg_addr; read returns [7:0] reg_rdata
//   4 (R)   CRC32_LIVE: reads live 32-bit CRC output directly (via BA regs 0x08..0x0B)
//   5 (W)   SOFT_RST: bit 0 resets flex_bitassist
//   6 (W)   FAST_FEED_BYTE: writes directly to BA_CRC_FEED_BYTE (0x0C) in 1 MMIO write!
//   7 (R)   STATUS: [7:0]=BA_STATUS, [8]=assist_tx_p, [9]=assist_tx_n, [10]=assist_ev
`default_nettype none

module bitassist_harness (
    input  wire logic        clk,
    input  wire logic        reset,
    input  wire logic [2:0]  avs_address,
    input  wire logic        avs_write,
    input  wire logic [31:0] avs_writedata,
    input  wire logic        avs_read,
    output logic [31:0]      avs_readdata
);
  logic [31:0] cycles;
  logic        soft_rst_r;
  logic [4:0]  rd_addr_r;

  wire        ba_we    = avs_write && (avs_address == 3'd2 || avs_address == 3'd6);
  wire [4:0]  ba_addr  = (avs_address == 3'd6) ? 5'h0C :
                         (avs_write && avs_address == 3'd2) ? avs_writedata[12:8] : rd_addr_r;
  wire [7:0]  ba_wdata = avs_writedata[7:0];
  logic [7:0] ba_rdata;

  logic [3:0] tx_stall, rx_en;
  logic       rx_bit, rx_valid, tx_p, tx_n, ba_ev;
  wire _unused_ba = |{tx_stall, rx_en, rx_bit, rx_valid, avs_writedata[31:13]};

  flex_bitassist u_ba (
      .clk            (clk),
      .rst_n          (!reset),
      .soft_rst       (soft_rst_r),
      .reg_we         (ba_we),
      .reg_addr       (ba_addr),
      .reg_wdata      (ba_wdata),
      .reg_rdata      (ba_rdata),
      .sh_tx_out      (4'hF),
      .sh_tx_shift    (4'h0),
      .sh_rx_shift    (4'h0),
      .sh_rx_bit      (4'h0),
      .tm_shift_rise  (4'h0),
      .tm_shift_fall  (4'h0),
      .pin_in         (13'h1FFF),
      .pin_rise       (13'd0),
      .pin_fall       (13'd0),
      .assist_tx_stall(tx_stall),
      .assist_rx_en   (rx_en),
      .assist_rx_bit  (rx_bit),
      .assist_rx_valid(rx_valid),
      .assist_tx_p    (tx_p),
      .assist_tx_n    (tx_n),
      .assist_ev      (ba_ev)
  );

  always_ff @(posedge clk) begin
    if (reset) begin
      cycles     <= 32'd0;
      soft_rst_r <= 1'b0;
      rd_addr_r  <= 5'd0;
    end else begin
      cycles <= cycles + 32'd1;
      if (avs_write) begin
        if (avs_address == 3'd3) rd_addr_r  <= avs_writedata[4:0];
        if (avs_address == 3'd5) soft_rst_r <= avs_writedata[0];
      end
    end

    if (avs_read) begin
      case (avs_address)
        3'd0: avs_readdata <= 32'h42415354; // "BAST"
        3'd1: avs_readdata <= cycles;
        3'd3: avs_readdata <= {24'd0, ba_rdata};
        3'd7: avs_readdata <= {21'd0, ba_ev, tx_n, tx_p, 8'd0};
        default: avs_readdata <= 32'd0;
      endcase
    end
  end
endmodule
`default_nettype wire
