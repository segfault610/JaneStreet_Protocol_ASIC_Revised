# FlexPSM — Programmable Protocol Emulator ASIC

**Competition Entry:** [Jane Street × Tiny Tapeout Protocol Emulator Competition](https://tinytapeout.com/competitions/jane-street-tt-protocol-emulator/)  
**Process:** IHP 130nm `sg13cmos5l` · **Area Budget:** 8×4 tiles · **Clock:** 60 MHz · **Top Module:** `tt_um_segfault610_flexpsm`

FlexPSM pairs a **strictly 2-cycle, hazard-free 8-bit PSM-16 Programmable State Machine** with an **autonomous 60 MHz WireFabric datapath** (4× fractional timers, 4× polymorphic 16-bit shifters with `MATCH_CONT` & `LUT4` modes, shared CRC/bit-stuff/NRZI/Manchester Bit-Assist, and an output-centric Pin Matrix) backed by **only 2 identical foundry IHP SRAM macros** (`RM_IHPSG13_1P_1024x16_c2_bm_bist`).

## Documentation

- [Architecture & Block Diagram](docs/architecture.md)
- [PSM-16 ISA, 256-Port I/O Map & Host SPI](docs/isa.md)
- [Verification Plan (Vplan)](docs/vplan.md)
- [Tiny Tapeout Datasheet](docs/info.md)

## Implemented Protocol Firmware (`programs/`)

All protocols are written purely in post-tapeout firmware using declarative `.fabric` blocks, `@driver` macros (`tools/lib/wirefab.inc`), and compile-time `@budget` WCET contracts statically verified by `tools/flexasm.py`:

- **Baseline:**
  - `programs/uart_loopback.fpsm` — Full-duplex UART (9600 baud – 3 Mbaud)
  - `programs/spi_master.fpsm` — Full-duplex SPI Master (Mode 0–3, 5–15 MHz, zero-CPU chained `CS_n`)
  - `programs/i2c_master.fpsm` — 400 kHz Open-Drain I²C Master with hardware clock stretching & ACK/NACK
  - `programs/uart_spi_bridge.fpsm` — Concurrent dual-protocol UART RX → SPI Master bridge
- **Stretch & Flexibility:**
  - `programs/eth_10base_t.fpsm` — 10BASE-T 10 Mbit/s IEEE 802.3 Manchester + hardware CRC-32
  - `programs/usb_ls_frame.fpsm` — USB Low-Speed 1.5 Mbit/s NRZI + N=6 bit-stuffing + differential SE0 EOP + CRC-16
  - `programs/can_node.fpsm` — CAN 2.0A 500 kbit/s N=5 bit-stuffing + hardware CRC-15
  - `programs/custom_lut4_proto.fpsm` — Post-tapeout custom 16-bit scrambled protocol + autonomous polymorphic `LUT4` hardware parity

## Quickstart Verification

```bash
# Assemble & statically prove WCET on all firmware programs
make -C tb asm

# Run complete frontend verification suite:
#   - PSM-16 golden-model differential test (flexsim.py vs RTL)
#   - Datapath unit tests (CRC-32, LUT4, I2C stretch, MATCH_CONT)
#   - 3 unbounded SymbiYosys k-induction formal proofs
#   - Mutation testing (100% kill rate)
#   - Full-chip Cocotb protocol suite (Generic SRAM + IHP SRAM MACROS=1)
make -C tb all

# Run Verilator full-chip Cocotb simulation with code coverage
make -C tb coverage

# Chameleon96 Cyclone V 60 MHz FPGA prototype
make -C fpga/sim
fpga/build.sh
fpga/load.sh /media/additional_space/FlexPSM_FPGA_build
python3 fpga/run_board.py 10
```
