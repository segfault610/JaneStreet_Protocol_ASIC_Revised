<!---
Tiny Tapeout Project Datasheet — FlexPSM (Jane Street Protocol Emulator Competition)
-->

## How it works

**FlexPSM** (`tt_um_segfault610_flexpsm`) is a post-tapeout programmable protocol emulator ASIC built for the **Jane Street × Tiny Tapeout Protocol Emulator Competition** on the IHP 130nm `sg13cmos5l` process (`8×4` tiles, `60 MHz` system clock).

Instead of hardcoding fixed UART/SPI/I²C peripherals or replicating a large multi-core processor array, FlexPSM uses a clean **Two-Plane Split Architecture** across 18 modular SystemVerilog files backed by only **2 foundry SRAM macros** (`RM_IHPSG13_1P_1024x16_c2_bm_bist`):

1. **Control & Memory Plane (`flex_psm16`, `flex_dmem_queues`, `flex_sys_regs`, `flex_host_spi`):**
   - **PSM-16 Core:** Compact 8-bit programmable state machine (`8` registers `r0..r7`, `10-bit` PC addressing `1024×16-bit` IMEM, `8-deep` hardware call stack, folded 3-group ALU, zero pipeline hazards).
   - **Strictly 2 clock cycles per non-WAIT instruction** (`30 MIPS` at `60 MHz`), including single-port DMEM `LD` via overlapped next-instruction IMEM pre-fetch into a registered `ir_reg` (hiding the 7.5 ns Slow-corner SRAM read path).
   - Zero-jitter event `WAIT` and deadline-checked `WAIT_T` with a hardware sticky `MISSED` (`M`) deadline flag.
   - **2 KB DMEM Ring Queue Engine (`Q0..Q7`):** Partitions the second SRAM macro into 8 configurable FIFO rings (`16 B–2048 B`) with overflow/underflow guards and zero-stall arbitration between live PSM execution and 15 MHz Host SPI bursts.

2. **Wire-Speed Datapath Plane (`flex_wirefab_subsys` — Autonomous 60 MHz WireFabric):**
   - **4× Dual-Mode Fractional Timers (`TM0..TM3`):** 12-bit integer + 8-bit fractional divider + 3-bit prescaler (`÷1..÷128`, `60 Hz – 15 MHz`), `EXT_PIN_CLK` slave clocking, asymmetric `DUAL_PWM` (WS2812), `DEADLINE_16`, hardware chaining (auto SPI `CS_n`), hardware Pin-Matches-Output I²C clock stretching, and 1-rule edge-blanked clock recovery.
   - **4× Polymorphic 16-bit Shifters (`SH0..SH3`):** Double-buffered 8/16-bit TX/RX with zero-logic bit-reversed aliases, auto Start/Stop/ACK framing, continuous 16-bit masked `MATCH_CONT` pattern detection (Ethernet SFD `0x55D5` / USB SYNC), and polymorphic **4-input Look-Up Table (`LUT4`)** mode reusing `SHIFTBUF` for zero-CPU combinational logic.
   - **Shared Bit-Assist Unit (`flex_bitassist`):** Configurable 1–32-bit CRC engine (2-cycle byte feed, 1-bit feed, inline TX/RX auto-tap; CRC-5/8/15/16/32), configurable CAN (`N=5`) & USB (`N=6`) bit-stuffer/destuffer, NRZI & IEEE 802.3 Manchester 10 Mbit/s TX/RX line codec, and differential USB `SE0` force/detect.
   - **Output-Centric Pin Matrix (`flex_pinmux`):** 19 protocol pins (`P0..P7` bidir/open-drain on `uio[7:0]`, `P8..P12` inputs on `ui[7:3]`, `P13..P18` outputs on `uo[7:2]`) with 2-FF input synchronizers, edge detectors, `PIN_EV0..3` latches, and formally proven open-drain safety.

3. **Unified Assembler & Static WCET Toolchain (`tools/flexasm.py`):**
   - Declarative `.fabric { ... }` wiring blocks automatically check resource/pin conflicts, compute exact fractional baud dividers, emit `init_fabric:` setup code, and run `flexcheck` static CFG Worst-Case Execution Time (`@budget`) verification before simulation.

### Pin Mapping & Silicon Summary

- **Host SPI Target (Mode 0, up to 15 MHz):** `ui[0]=host_sck`, `ui[1]=host_cs_n`, `ui[2]=host_mosi`, `uo[0]=host_miso`, `uo[1]=host_irq`.
- **Protocol Pins (software-routed per program):** `uio[7:0]=P0..P7` (bidirectional / open-drain, e.g., UART TX/RX, SPI MOSI/MISO/SCLK/CS_n, I²C SDA/SCL, CAN, USB D+/D-, 10BASE-T, WS2812), `ui[7:3]=P8..P12` (protocol/LUT4 inputs), `uo[7:2]=P13..P18` (protocol/LUT4 outputs).
- **Physical Sign-Off (IHP 130nm `sg13cmos5l`, `8×4` tiles):** `64.25 MHz` Slow (`1.08 V, 125°C`) / `103.46 MHz` Typical / `157.04 MHz` Fast, `0` setup/hold/DRC/antenna/LVS errors, `39.6%` total utilization, Tiny Tapeout KLayout Precheck PASS.

## How to test

1. Connect a Mode 0 SPI host (up to 15 MHz) to `ui[0]` (`host_sck`), `ui[1]` (`host_cs_n`), `ui[2]` (`host_mosi`), and `uo[0]` (`host_miso`).
2. Issue `GET_ID` (`0x00`) and verify the chip replies `b"FPSM"`. Optionally read `GET_STATUS` (`0x01`) for `{halted, running, missed, irq, q1_ne, q0_nf}`, live `PC`, and `Q0`/`Q1` counts.
3. Assemble any of the 12 protocol programs in `programs/` (`uart_loopback`, `spi_master`, `spi_slave`, `i2c_master`, `uart_spi_bridge`, `eth_10base_t`, `eth_rx_sfd`, `usb_ls_frame`, `can_node`, `ws2812_tx`, `custom_lut4_proto`, `deadline_check`) with `python3 tools/flexasm.py programs/<name>.fpsm`, load it via `WRITE_IMEM` (`0x10`), and start execution via `SET_CTRL` (`0x02, 0x01`).
4. Stream protocol payloads live through `PUSH_QUEUE(0)` (`0x20`) and read responses from `POP_QUEUE(1)` (`0x31`) when `uo[1]` (`host_irq`) asserts.
5. **Verification:** Verified by `7` per-block unit testbenches, `2` per-subsystem testbenches, `4` SymbiYosys + Z3 unbounded k-induction formal proofs, `19` full-chip Cocotb tests (directed protocols, fault injection, negative tests, and Constrained-Random Verification — **`98.1%` RTL line coverage** and **`20/20` functional coverage** across Generic SRAM, IHP Foundry SRAM `MACROS=1`, Verilator, and Post-Layout Gate-Level `GATES=yes`), plus **9 live 60 MHz hardware tests** on a Cyclone V SoC-FPGA.

## External hardware

No special external components are required beyond optional pull-up resistors (`2.2–4.7 kΩ`) on `uio[0]` and `uio[1]` when operating in open-drain I²C mode, or simple wire jumpers for self-test loopbacks (`P0↔P1`).
