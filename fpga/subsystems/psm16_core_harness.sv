// Standalone FPGA Verification Harness 1: PSM-16 Control Core (flex_psm16)
// Avalon-MM Slave at 0xFF230000 (word offsets 0..7):
//   0 (R)   ID = 0x50534D31 ("PSM1")
//   1 (R)   32-bit cycle counter (counts active core run cycles!)
//   2 (R/W) CTRL: [0]=run, [1]=soft_rst, [2]=clear_cycles
//   3 (W)   IMEM write: [25:16]=addr[9:0], [15:0]=word[15:0] (when run==0)
//   4 (R)   STATUS: [9:0]=pc, [13:10]=flags{M,E,C,Z}, [14]=halted, [15]=irq_seen
//   5 (R)   SCRATCH[3:0] packed (32 bits: {scratch[3], scratch[2], scratch[1], scratch[0]})
//   6 (R)   SCRATCH[7:4] packed (32 bits: {scratch[7], scratch[6], scratch[5], scratch[4]})
//   7 (R/W) EV_IN: [7:0]=ev_bank0, [15:8]=ev_bank1 (for testing WAIT / WAIT_T / MISSED!)
`default_nettype none

module psm16_core_harness (
    input  wire logic        clk,
    input  wire logic        reset,
    input  wire logic [2:0]  avs_address,
    input  wire logic        avs_write,
    input  wire logic [31:0] avs_writedata,
    input  wire logic        avs_read,
    output logic [31:0]      avs_readdata
);
  logic        run_r, soft_rst_r, irq_seen_r;
  logic [31:0] run_cycles;
  logic [15:0] ev_in_r;
  logic [7:0]  scratch [0:7];

  // 1024x16 IMEM
  logic        imem_en, core_imem_en;
  logic [9:0]  core_imem_addr;
  logic [15:0] imem_rdata;
  wire         host_imem_we = avs_write && (avs_address == 3'd3) && !run_r;

  flex_imem u_imem (
      .clk  (clk),
      .en   (run_r ? core_imem_en : host_imem_we),
      .we   (host_imem_we),
      .be   (2'b11),
      .addr (run_r ? core_imem_addr : avs_writedata[25:16]),
      .wdata(avs_writedata[15:0]),
      .rdata(imem_rdata)
  );
  assign imem_en = core_imem_en;
  wire _unused_imem_en = imem_en | (|avs_writedata[31:26]);

  // Core I/O & Status
  logic        io_re, io_we, q_ld, q_st, q_inc, halted, irq_pulse, dmem_busy;
  logic [7:0]  io_addr, io_wdata, q_wdata;
  logic [2:0]  q_sel;
  logic [3:0]  tm_clr, flags;
  logic [9:0]  pc;
  wire  [7:0]  io_rdata = (io_addr >= 8'h10 && io_addr <= 8'h17) ? scratch[io_addr[2:0]] :
                          (io_addr == 8'h00) ? ev_in_r[7:0] : 8'd0;
  wire _unused_core = |{io_re, q_ld, q_st, q_inc, q_sel, q_wdata, tm_clr, dmem_busy};

  flex_psm16 u_core (
      .clk         (clk),
      .rst_n       (!reset),
      .soft_rst    (soft_rst_r),
      .run         (run_r),
      .imem_en     (core_imem_en),
      .imem_addr   (core_imem_addr),
      .imem_rdata  (imem_rdata),
      .io_re       (io_re),
      .io_we       (io_we),
      .io_addr     (io_addr),
      .io_wdata    (io_wdata),
      .io_rdata    (io_rdata),
      .q_ld        (q_ld),
      .q_st        (q_st),
      .q_auto_inc  (q_inc),
      .q_sel       (q_sel),
      .q_wdata     (q_wdata),
      .q_rdata     (8'hA5),
      .ev_bank0    (ev_in_r[7:0]),
      .ev_bank1    (ev_in_r[15:8]),
      .ev_bank2    (8'd0),
      .ev_bank3    (8'd0),
      .pin_in      (13'd0),
      .tm_clr_pulse(tm_clr),
      .pc_out      (pc),
      .flags_out   (flags),
      .halted_out  (halted),
      .irq_pulse   (irq_pulse),
      .dmem_busy   (dmem_busy)
  );

  integer i;
  always_ff @(posedge clk) begin
    if (reset) begin
      run_r      <= 1'b0;
      soft_rst_r <= 1'b0;
      irq_seen_r <= 1'b0;
      run_cycles <= 32'd0;
      ev_in_r    <= 16'd0;
      for (i = 0; i < 8; i = i + 1) scratch[i] <= 8'd0;
    end else begin
      if (run_r && !halted && !soft_rst_r) run_cycles <= run_cycles + 32'd1;
      if (irq_pulse) irq_seen_r <= 1'b1;
      if (soft_rst_r) begin
        irq_seen_r <= 1'b0;
        for (i = 0; i < 8; i = i + 1) scratch[i] <= 8'd0;
      end else if (io_we && io_addr >= 8'h10 && io_addr <= 8'h17) begin
        scratch[io_addr[2:0]] <= io_wdata;
      end

      if (avs_write) begin
        case (avs_address)
          3'd2: begin
            run_r      <= avs_writedata[0];
            soft_rst_r <= avs_writedata[1];
            if (avs_writedata[2]) run_cycles <= 32'd0;
          end
          3'd7: ev_in_r <= avs_writedata[15:0];
          default: ;
        endcase
      end
    end

    if (avs_read) begin
      case (avs_address)
        3'd0: avs_readdata <= 32'h50534D31; // "PSM1"
        3'd1: avs_readdata <= run_cycles;
        3'd2: avs_readdata <= {30'd0, soft_rst_r, run_r};
        3'd4: avs_readdata <= {16'd0, irq_seen_r, halted, flags, pc};
        3'd5: avs_readdata <= {scratch[3], scratch[2], scratch[1], scratch[0]};
        3'd6: avs_readdata <= {scratch[7], scratch[6], scratch[5], scratch[4]};
        3'd7: avs_readdata <= {16'd0, ev_in_r};
        default: avs_readdata <= 32'd0;
      endcase
    end
  end
endmodule
`default_nettype wire
