<!---
Tiny Tapeout Project Datasheet — FlexPSM (Jane Street Protocol Emulator Competition)
-->

## How it works

**FlexPSM** is a general-purpose, post-tapeout programmable protocol emulator ASIC built for the **Jane Street × Tiny Tapeout Protocol Emulator Competition** on the IHP 130nm `sg13cmos5l` process (8×4 tiles, 60 MHz).

Rather than hardcoding fixed UART/SPI/I²C peripherals or building a large multi-core pipeline, FlexPSM cleanly separates protocol emulation into three orthogonal layers:

1. **Control Plane — Deterministic 2-Cycle PSM-16 Core (`src/flex_psm16.sv`):**
   - Ultra-compact 8-bit Programmable State Machine (8 registers `r0..r7`, 10-bit PC addressing 1024×16-bit IMEM, 8-deep hardware call stack, folded 3-group ALU, zero pipeline hazards).
   - **Strictly 2 clock cycles per non-WAIT instruction** (30 MIPS at 60 MHz) — including single-port DMEM `LD` via overlapped next-instruction IMEM fetch!
   - Zero-jitter event `WAIT` and deadline-checked `WAIT_T` with a sticky `MISSED` deadline flag.

2. **Wire-Speed Datapath Plane — Autonomous 60 MHz WireFabric + Bit-Assist Fabric:**
   - **4× Dual-Mode Fractional Timers (`TM0..TM3`):** 12-bit integer + 8-bit fractional divider + 3-bit prescaler (60 Hz – 15 MHz), `EXT_PIN_CLK` slave clocking, `DUAL_PWM`, `DEADLINE_16`, hardware timer chaining (auto SPI `CS_n`), hardware Pin-Matches-Output I²C clock stretching, and single-edge-per-tick resync.
   - **4× Polymorphic 16-bit Shifters (`SH0..SH3`):** Double-buffered 8/16-bit TX/RX with bit-reversed aliases, auto Start/Stop/ACK framing, continuous 16-bit masked `MATCH_CONT` pattern detection (USB SYNC / Ethernet SFD), and polymorphic **4-input Look-Up Table (`LUT4`)** mode reusing `SHIFTBUF` for zero-CPU combinational logic.
   - **Shared Bit-Assist Unit (`BITASSIST`):** Configurable 1–32-bit CRC engine (CRC-5/8/15/16/32), configurable CAN (N=5) & USB (N=6) bit-stuffer/destuffer, NRZI & IEEE 802.3 Manchester 10 Mbit/s line codec, and differential USB `SE0` force/detect.
   - **Output-Centric Pin Matrix (`PINMUX`):** 19 protocol pins with 2-FF input synchronizers, edge detectors, and mutual-exclusion output ownership with mathematically proven open-drain safety.
   - **2× Foundry IHP SRAM Macros (`RM_IHPSG13_1P_1024x16_c2_bm_bist`):** 1024×16 IMEM + 2048×8 DMEM partitioned into 8 virtual hardware ring queues (`Q0..Q7`) with zero-stall arbitration between the PSM and live Host SPI bursts.

3. **Unified Software & Static WCET Toolchain (`tools/flexasm.py`):**
   - Declarative `.fabric { ... }` wiring blocks automatically check for pin/resource conflicts, calculate exact fractional baud dividers, and synthesize `init_fabric:` boot code.
   - Zero-overhead `@driver` macros (`tools/lib/wirefab.inc`) and `flexcheck` static CFG Worst-Case Execution Time (WCET) verification prove exact cycle budgets before simulation.

## How to test

1. Connect a Mode 0 SPI host (up to 15 MHz) to `ui[0]` (`host_sck`), `ui[1]` (`host_cs_n`), `ui[2]` (`host_mosi`), and `uo[0]` (`host_miso`).
2. Issue `GET_ID` (`0x00`) and verify the chip replies `b"FPSM"`.
3. Assemble any protocol program in `programs/` with `python3 tools/flexasm.py programs/uart_loopback.fpsm`, load it via `WRITE_IMEM` (`0x10`), and start execution via `SET_CTRL` (`0x02, 0x01`).
4. Stream protocol payloads live through `PUSH_QUEUE(0)` (`0x20`) and read responses from `POP_QUEUE(1)` (`0x31`) when `uo[1]` (`host_irq`) asserts.
5. Twelve ready-to-run protocol and negative-test programs are included in `programs/` (UART 3 Mbaud, SPI Master 5 MHz, SPI Slave `EXT_CLK`, I²C 400 kHz with hardware clock stretching, Concurrent UART↔SPI Bridge, 10BASE-T Ethernet Manchester TX & SFD/CRC-32 RX, USB 1.1 Low-Speed NRZI/SE0, CAN 2.0A Bit-Stuff + CRC-15, WS2812 800 kHz RGB LED, Custom 16-bit + `LUT4`, and a deadline-overrun negative test), verified by 14 full-chip Cocotb tests (RTL, IHP SRAM, Verilator coverage, and post-layout Gate-Level), 4 unbounded formal proofs, 12/12 mutation kills, and 9 live 60 MHz hardware tests on a Cyclone V SoC-FPGA.

## External hardware

No special external components are required beyond optional pull-up resistors (e.g., 2.2–4.7 kΩ) on `uio[0]` and `uio[1]` when operating in open-drain I²C mode, or loopback jumpers for self-testing.
