// Standalone FPGA Verification Harness 3: WireFabric Shifter + Timer + Pin Matrix
// Avalon-MM Slave at 0xFF230000 (word offsets 0..7):
//   0 (R)   ID = 0x57464142 ("WFAB")
//   1 (R)   32-bit cycle counter
//   2 (W)   SH_WR: [11:8]=addr, [7:0]=data  | (R) SH_RD: [7:0]=sh_rdata (at last rd_sel)
//   3 (W)   TM_WR: [11:8]=addr, [7:0]=data  | (R) TM_RD: [7:0]=tm_rdata
//   4 (W)   PM_WR: [12:8]=addr, [7:0]=data  | (R) PM_RD: [7:0]=pm_rdata
//   5 (R/W) PIN_STIM: [12:0]=external pin_in override (when bit 16=1), [17]=soft_rst, [23:18]=rd_addr
//   6 (R)   LIVE_OUT: [0]=sh_tx, [1]=sh_lut4, [2]=sh_flag, [3]=tm_out, [4]=tm_active, [5]=tm_flag,
//                     [15:8]=uio_out, [23:16]=uio_oe, [29:24]=uo_proto_out
//   7 (R)   TM_RISE_CNT: 32-bit count of tm_shift_rise pulses (proves fractional baud & I2C stretch!)
`default_nettype none

module wirefab_harness (
    input  wire logic        clk,
    input  wire logic        reset,
    input  wire logic [2:0]  avs_address,
    input  wire logic        avs_write,
    input  wire logic [31:0] avs_writedata,
    input  wire logic        avs_read,
    output logic [31:0]      avs_readdata
);
  logic [31:0] cycles, tm_rise_cnt;
  logic [23:0] stim_r;

  wire        soft_rst = stim_r[17];
  wire        ext_ov   = stim_r[16];
  wire [4:0]  rd_addr  = stim_r[22:18];

  logic [7:0]  sh_rdata, tm_rdata, pm_rdata;
  logic        tm_out, tm_active, tm_sr, tm_sf, tm_lp, tm_sp, tm_flag;
  logic        sh_tx, sh_txs, sh_rxs, sh_rxb, sh_lut4, sh_bufl, sh_flag;
  logic [7:0]  uio_out, uio_oe;
  logic [5:0]  uo_proto;
  logic [12:0] pin_sync, pin_rise, pin_fall;
  logic [3:0]  pin_ev;

  wire [7:0]  uio_wire = ext_ov ? stim_r[7:0] : ~(uio_oe & ~uio_out);
  wire [4:0]  ui_proto = stim_r[12:8];
  wire _unused_wf = |{sh_txs, sh_rxs, sh_rxb, pin_ev, avs_writedata[31:24], stim_r[23]};

  flex_pinmux u_pm (
      .clk(clk), .rst_n(!reset), .soft_rst(soft_rst),
      .reg_we(avs_write && avs_address == 3'd4),
      .reg_addr((avs_write && avs_address == 3'd4) ? avs_writedata[12:8] : rd_addr),
      .reg_wdata(avs_writedata[7:0]), .reg_rdata(pm_rdata),
      .gpio_out_lo(8'd0), .gpio_out_hi(6'd0), .gpio_oe_lo(8'd0),
      .sh_tx_out({3'b111, sh_tx}), .tm_out({3'b000, tm_out}),
      .assist_tx_p(1'b0), .assist_tx_n(1'b1), .lut4_out({3'b000, sh_lut4}),
      .uio_in(uio_wire), .ui_proto_in(ui_proto),
      .uio_out(uio_out), .uio_oe(uio_oe), .uo_proto_out(uo_proto),
      .pin_sync(pin_sync), .pin_rise(pin_rise), .pin_fall(pin_fall), .pin_ev_flags(pin_ev)
  );

  flex_timer #(.IDX(0)) u_tm (
      .clk(clk), .rst_n(!reset), .soft_rst(soft_rst),
      .reg_we(avs_write && avs_address == 3'd3),
      .reg_addr((avs_write && avs_address == 3'd3) ? avs_writedata[11:8] : rd_addr[3:0]),
      .reg_wdata(avs_writedata[7:0]), .reg_rdata(tm_rdata),
      .pin_in(pin_sync), .pin_rise(pin_rise), .pin_fall(pin_fall),
      .sh_buf_loaded({3'b0, sh_bufl}), .tm_active_all({3'b0, tm_active}), .wait_clr_pulse(1'b0),
      .tm_out(tm_out), .tm_active(tm_active), .tm_shift_rise(tm_sr), .tm_shift_fall(tm_sf),
      .tm_load_pulse(tm_lp), .tm_store_pulse(tm_sp), .tm_flag(tm_flag)
  );

  flex_shifter u_sh (
      .clk(clk), .rst_n(!reset), .soft_rst(soft_rst),
      .reg_we(avs_write && avs_address == 3'd2), .reg_re(avs_read && avs_address == 3'd2),
      .reg_addr((avs_write && avs_address == 3'd2) ? avs_writedata[11:8] : rd_addr[3:0]),
      .reg_wdata(avs_writedata[7:0]), .reg_rdata(sh_rdata),
      .tm_shift_rise({3'b0, tm_sr}), .tm_shift_fall({3'b0, tm_sf}),
      .tm_load_pulse({3'b0, tm_lp}), .tm_store_pulse({3'b0, tm_sp}),
      .pin_in(pin_sync), .chain_in(1'b1),
      .assist_rx_bit(1'b0), .assist_rx_valid(1'b0), .assist_rx_en(1'b0), .assist_tx_stall(1'b0),
      .tx_out(sh_tx), .tx_shift_pulse(sh_txs), .rx_shift_pulse(sh_rxs),
      .rx_bit_sampled(sh_rxb), .lut4_out(sh_lut4), .buf_loaded(sh_bufl), .sh_flag(sh_flag)
  );

  always_ff @(posedge clk) begin
    if (reset) begin
      cycles      <= 32'd0;
      tm_rise_cnt <= 32'd0;
      stim_r      <= 24'h001FFF;
    end else begin
      cycles <= cycles + 32'd1;
      if (soft_rst) tm_rise_cnt <= 32'd0;
      else if (tm_sr) tm_rise_cnt <= tm_rise_cnt + 32'd1;
      if (avs_write && avs_address == 3'd5) stim_r <= avs_writedata[23:0];
      if (avs_write && avs_address == 3'd7) tm_rise_cnt <= 32'd0;
    end

    if (avs_read) begin
      case (avs_address)
        3'd0: avs_readdata <= 32'h57464142; // "WFAB"
        3'd1: avs_readdata <= cycles;
        3'd2: avs_readdata <= {24'd0, sh_rdata};
        3'd3: avs_readdata <= {24'd0, tm_rdata};
        3'd4: avs_readdata <= {24'd0, pm_rdata};
        3'd5: avs_readdata <= {8'd0, stim_r};
        3'd6: avs_readdata <= {2'd0, uo_proto, uio_oe, uio_out, 2'd0, tm_flag, tm_active, tm_out, sh_flag, sh_lut4, sh_tx};
        3'd7: avs_readdata <= tm_rise_cnt;
        default: avs_readdata <= 32'd0;
      endcase
    end
  end
endmodule
`default_nettype wire
