# FlexPSM — Programmable Protocol Emulator ASIC

**Competition Entry:** [Jane Street × Tiny Tapeout Protocol Emulator Competition](https://tinytapeout.com/competitions/jane-street-tt-protocol-emulator/)  
**Process:** IHP 130nm `sg13cmos5l` · **Area Budget:** 8×4 tiles (`1.225 mm²`) · **Clock:** 60 MHz · **Top Module:** `tt_um_segfault610_flexpsm`

FlexPSM speaks **UART, SPI (Master & Slave), I²C (with real clock stretching), CAN 2.0A, USB Low-Speed, 10BASE-T Ethernet, WS2812 LEDs, and custom post-tapeout protocols** — **none of them hardcoded in silicon.** Every protocol is a small `.fpsm` program loaded into SRAM after power-up.

> **New to computer architecture, hardware protocols, or SoC-FPGAs?** Start with **[docs/start_here.md](docs/start_here.md)** for a plain-English walkthrough and guide to explaining every part of the chip!

---

## Why FlexPSM Is Different (Simple Yet Unique)

Instead of hardcoding fixed peripherals, bit-banging pins on a slow CPU, or cloning a multi-core bit-banging processor array, FlexPSM uses a clean **Two-Plane Split Architecture** backed by **only 2 identical foundry SRAM macros** (`RM_IHPSG13_1P_1024x16_c2_bm_bist`):

1. **Plane 1 — Simple Control Brain (`PSM-16`):** One strictly 2-cycle, hazard-free 8-bit state machine (8 registers, 1024-word IMEM, registered `ir_reg` pre-fetch). Easy to read, easy to debug, and enables **compile-time WCET proofs (`flexcheck @budget`)** plus a runtime **sticky `MISSED` (`M`) deadline flag**.
2. **Plane 2 — Autonomous 60 MHz `WireFabric`:** 4 fractional timers (with I²C clock stretching, `CHAIN`, `EXT_CLK`, `PWM`, and 1-rule edge-blanked clock recovery), 4 polymorphic 16-bit shifters (morphing into TX, RX, 16-bit `MATCH_CONT` pattern detectors, or **4-input `LUT4` combinational glue logic**), 1 shared parameterized CRC/bit-stuff/NRZI/Manchester `Bit-Assist`, and a formally proven **Output-Centric Pin Matrix**.

---

## Documentation

| Document | What's Inside |
|---|---|
| **[Start Here](docs/start_here.md)** | Plain-English beginner's guide, glossary, and how to justify FlexPSM to judges |
| **[Architecture Spec](docs/architecture.md)** | Block-by-block breakdown, design ideas, and honest tradeoffs/limitations |
| **[ISA & Register Map](docs/isa.md)** | PSM-16 16-bit instructions, 256-port I/O map, and 15 MHz Host SPI commands |
| **[Modular Block & Subsystem Specs](docs/specs/README.md)** | Individual plain-English Spec + Mini-Vplan for every modularized DUT, subsystem, and the top module |
| **[Verification Plan (Vplan)](docs/vplan.md)** | 7 verification layers, **19** full-chip tests (incl. CRV & 20/20 functional coverage), 7 unit TBs, 2 subsystem TBs, 4 formal proofs, **98.1%** `src/` line coverage, real bugs caught, and honest gaps |
| **[Chameleon96 FPGA Guide](docs/fpga_guide.md)** | Building/loading 4 standalone `.rbf` images and running standalone C tests via `/dev/mem` |
| **[Tiny Tapeout Datasheet](docs/info.md)** | Shuttle submission datasheet |

---

## Implemented Post-Tapeout Firmware Programs (`programs/` — 12 Programs)

All 12 programs assemble into `3.4%–11.5%` of IMEM and pass static `flexcheck @budget` WCET verification:

- **Baseline & Slave Modes:** `uart_loopback.fpsm`, `spi_master.fpsm`, `spi_slave.fpsm` (`EXT_CLK`), `i2c_master.fpsm` (open-drain + clock stretching + NACK), `uart_spi_bridge.fpsm` (concurrent dual-protocol bridge)
- **Stretch Goals:** `eth_10base_t.fpsm` (10 Mbit/s Manchester + CRC-32), `eth_rx_sfd.fpsm` (`MATCH_CONT 0x55D5` + CRC-32 error detection), `usb_ls_frame.fpsm` (1.5 Mbit/s NRZI + N=6 stuff + SE0 + CRC-16), `can_node.fpsm` (500 kbit/s + N=5 stuff + CRC-15)
- **Post-Tapeout Flexibility & Negative Stress:** `ws2812_tx.fpsm` (800 kHz 1-wire `DUAL_PWM`), `custom_lut4_proto.fpsm` (16-bit scrambled proto + hardware `LUT4`), `deadline_check.fpsm` (deliberate overrun proving sticky `MISSED` flag)

---

## Verification & Physical Sign-Off Summary

| Check | Result |
|---|---|
| **Frontend Suite (`make -C tb all`)** | **12/12** asm+WCET, **7/7** per-block unit TBs, **2/2** subsystem TBs, **4/4** unbounded formal proofs, **19/19** Generic & **19/19** IHP SRAM (`MACROS=1`) Cocotb (incl. Constrained-Random Verification) |
| **Code & Functional Coverage (Verilator, 19 tests)** | **98.1%** `src/` RTL line coverage (`1,988/2,027`, 7 modules at 100%), **63.0%** strict combined line+toggle+branch, **20/20 (100%)** functional coverage bins |
| **Chameleon96 Cyclone V FPGA (60 MHz)** | **4/4** standalone `.rbf` images + **9** live on-board C tests PASS (`0` errors, `+2.04 ns` Slow 100°C slack) |
| **IHP 130nm `sg13cmos5l` Physical Sign-Off** | **64.25 MHz Slow / 103.46 MHz Typ / 157.04 MHz Fast** (GitHub Actions LibreLane), **0 setup / 0 hold violations**, **0 DRC**, **0 antenna**, **0 LVS**, **Tiny Tapeout KLayout Precheck PASS**, **Post-Layout `GATES=yes` PASS**, **39.6% total util**, **~10.3 mW** |

## Quickstart

```bash
make -C tb all        # Full frontend verification suite (~30 s)
make -C tb coverage   # Verilator 19-test simulation + RTL & functional coverage (~4 s)
```
