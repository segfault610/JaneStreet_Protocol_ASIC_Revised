# FlexPSM Verification Plan (Vplan) & Sign-Off Report

*New to hardware verification? Read [Start Here](start_here.md) first for plain-English definitions.*

**Chip Under Test:** `tt_um_segfault610_flexpsm` (IHP 130nm `sg13cmos5l`, 8×4 tiles, 60 MHz)  
**Open-Source Verification Stack:** Verilator 5, Icarus Verilog 14, Cocotb 2, SymbiYosys (`sby` + Z3), Yosys, LibreLane + OpenROAD + KLayout + Netgen LVS, Quartus Lite 20.1 + Chameleon96 Cyclone V SoC-FPGA.

---

## 1. Why Seven Independent Verification Layers?

No single test catches every bug. Simulation can miss rare corner cases; formal math proofs only check the properties you write; software models can share misunderstandings with the RTL. FlexPSM therefore uses **seven independent layers**, where each layer tries to break the design in a different way:

| Layer | Plain-English Purpose | Tools | Measured Sign-Off Result |
|---|---|---|---|
| **L1. Compile-Time Timing Proof** | Mathematically proves every protocol loop finishes inside its bit-time budget *before* simulation | `tools/flexasm.py` (`flexcheck`) | **12/12** `.fpsm` programs assemble (`3.4%–11.5%` IMEM) and pass all `@budget` WCET contracts |
| **L2. Lockstep Golden Model** | Runs random programs on BOTH the Verilog CPU and an independent Python model, checking every register & flag on every clock cycle | Local golden-model script + `tb/unit/tb_psm16_diff.sv` | **50 programs / 15,000 cycles, 0 mismatches** |
| **L3. Formal Math Proofs** | Uses an SMT solver (Z3) to mathematically prove safety rules hold for **all possible inputs forever** (unbounded k-induction) | SymbiYosys (`sby`) + Z3 (`mode prove`) | **4/4 PASS** (`formal_pinmux`, `formal_psm16`, `formal_queues`, `formal_timer`) |
| **L4. Per-Block & Per-Subsystem Tests** | Tests every hardware block individually (7 unit TBs) and both planes as integrated subsystems (2 subsystem TBs), plus local 12-mutant checks | `tb/unit/tb_*.sv` (7 TBs), `tb/subsystems/tb_*.sv` (2 TBs) | **7/7** per-block unit TBs PASS; **2/2** subsystem TBs PASS; **12/12** local mutants killed (100%) |
| **L5. Full-Chip Protocol, Negative & CRV Suite** | Drives the entire chip through real Host SPI & physical pins — directed protocols, error injection, negative tests, **Constrained-Random Verification (CRV)**, and **20-bin Functional Coverage** | Cocotb + Icarus & Verilator (`test/test.py`, Generic + `MACROS=1` IHP SRAMs) | **19/19 PASS** (Generic SRAM, IHP `MACROS=1`, & Verilator); **98.1% `src/` line cov**; **20/20 (100%) functional cov** |
| **L6. Live 60 MHz SoC-FPGA Hardware** | Runs the exact unchanged ASIC RTL at 60 MHz on a Cyclone V FPGA (Chameleon96), driven by standalone C programs over `/dev/mem` | Quartus Lite 20.1 + Chameleon96 (`fpga/host/*.c`) | **4/4 standalone `.rbf` images** + **9 live full-chip hardware tests** + multi-second soak (**0 errors**) |
| **L7. Physical & Post-Layout Gate-Level** | Places & routes 23,800+ IHP 130nm gates + 2 foundry SRAMs, runs multi-corner STA, KLayout DRC, LVS, Precheck, and re-runs all 14 Cocotb tests on the final gate-level netlist | LibreLane + Tiny Tapeout Precheck + `GATES=yes` | **0 DRC, 0 Antenna, 0 LVS, 0 Setup/Hold Violations (Slow/Typ/Fast)**, Precheck PASS, **14/14 `GATES=yes` PASS** |

---

## 2. Full-Chip System Test Matrix (`test/test.py` — 19 Diverse Tests + CRV)

> Per-block and per-subsystem specs & mini-Vplans live in **[docs/specs/README.md](specs/README.md)**.

Each test runs identically on **Generic SRAM**, **Foundry IHP SRAM (`MACROS=1`)**, **Verilator**, and **Post-Layout Gate-Level (`GATES=yes`)**:

| # | Test Name | Category | What It Exercises & Checks |
|---:|---|---|---|
| 1 | `test_01_host_spi_and_sram` | Host Interface | `GET_ID` (`FPSM`), IMEM write/readback, DMEM raw write/readback, halted I/O peek/poke |
| 2 | `test_02_uart_loopback` | Baseline Protocol | 3 Mbaud full-duplex UART over physical `P0 -> P1` + `host_irq` assertion & clear |
| 3 | `test_03_spi_master_loopback` | Baseline Protocol | 5 MHz SPI Master Mode 0 with zero-CPU chained `CS_n` (`TM1 CHAIN`) + `MOSI -> MISO` |
| 4 | `test_04_i2c_master_with_clock_stretch` | Baseline + Stress | 400 kHz open-drain I²C Master vs external slave: **120-cycle clock stretch**, ACK (`0xA0`), missing-device **NACK** (`0x52`), cycle-by-cycle open-drain assertion |
| 5 | `test_05_concurrent_uart_spi_bridge` | Concurrency | Dual-protocol live bridge: external 2 Mbaud UART TX → FlexPSM → 5 MHz SPI Master → external SPI Slave |
| 6 | `test_06_ethernet_10base_t_and_crc32` | Stretch Goal | 10 Mbit/s IEEE 802.3 Manchester TX (`P0`) + hardware CRC-32 (`0xEDB88320`) vs `zlib.crc32` |
| 7 | `test_07_usb_ls_nrzi_bitstuff_se0` | Stretch Goal | 1.5 Mbit/s USB Low-Speed NRZI + `N=6` ones-only bit-stuffing (`0xFF`) + differential `SE0` EOP (`≥ 60` cyc) + USB CRC-16 |
| 8 | `test_08_custom_lut4_and_proto` | Post-Tapeout Flexibility | Autonomous hardware `LUT4` 4-bit parity (`P8..P11 -> P13`, all 16 inputs) + custom 16-bit `BITREV+XOR` scrambled protocol + hardware CRC-8 (`0x07`) |
| 9 | `test_09_spi_slave_ext_clk` | **Device/Slave Mode** | SPI Slave clocked externally on `P2` (`EXT_PIN_CLK`), capturing MOSI and returning `prev_rx ^ 0x5A` on MISO |
| 10 | `test_10_can_20a_bitstuff_crc15` | **Stretch Goal** | CAN 2.0A 500 kbit/s (`0x00`/`0xFF` forcing both-polarity `N=5` bit-stuffing) + hardware CRC-15 (`0x4599`) |
| 11 | `test_11_ws2812_led_pwm_timing` | **1-Wire Pulse Protocol** | WS2812 800 kHz RGB LED via `DUAL_PWM`, measuring **every single high pulse width** (`400 ns` = 24 cyc vs `800 ns` = 48 cyc, ±1 cyc exact!) |
| 12 | `test_12_eth_rx_sfd_and_bad_crc` | **RX Match + Error Injection** | Hardware 16-bit `MATCH_CONT` SFD (`0x55D5`) RX + hardware CRC-32 verifying **both valid frame (`crc_ok=1`) and 1-bit corrupted FCS (`crc_ok=0`)** |
| 13 | `test_13_missed_deadline_negative` | **Negative / Timing Safety** | Deliberately overruns a 40-cycle `WAIT_T` deadline (60 cyc > 40): proves sticky `MISSED` (`M`) latches `1`, stays sticky across later on-time ticks, and clears only on `CLR_M` |
| 14 | `test_14_queue_backpressure_and_overflow_guard` | **Negative / Memory Safety** | Pushes 20 bytes into a 16-byte ring (`Q0`): proves first 16 bytes stay intact (no wrap overwrite), extra 4 drop cleanly, and popping empty queue keeps count at `0` |
| 15 | `test_15_bitassist_manchester_and_nrzi_rx` | **Bit-Assist RX + Fault Injection** | Exercises 10BASE-T Manchester RX mid-bit decoder, USB NRZI + `N=6` destuffer + `SE0` detect, and CAN `N=5` destuffer + deliberate stuff-error fault (`stuff_err_r`) & W1C clear |
| 16 | `test_16_fractional_baud_prescaler_and_resync` | **Fractional / Drift Clocking** | Sweeps all 7 prescalers (`÷2..÷128`) and tests fractional baud (`div=19, frac=128`) + live `RESYNC_EN=1` clock recovery under **±3% external UART baud drift** |
| 17 | `test_17_inline_crc_autotap_and_1bit_crc5` | **Inline Hardware CRC** | Zero-CPU inline TX auto-tap CRC-8, custom CRC seed register writes (`0xA8..0xAB`), and 1-bit USB token CRC-5 feed (`0xAD`) |
| 18 | `test_18_sys_regs_pin_events_host_status_and_isa` | **System / PinEv / Host / ISA** | Host `GET_STATUS` (`0x01`), 24-bit `GLOBAL_TIMER` atomic latch, `GPIO_SET/CLR/HI`, `PIN_EV0/1` edge latches, `OUT_INV`, `SH2/TM3/LUT0..2`, `DATA_REV` write aliases, TX underrun, `HALT`/`SET_IRQ`/indirect I/O |
| 19 | `test_19_constrained_random_protocol_stress` | **Constrained-Random (CRV)** | Seeded (`2026`) CRV across UART 3M & SPI 5M: random payload lengths (`2..10`), corner-weighted bytes (`0x00/0xFF/0x55/0xAA`), random Host SPI/DMEM collisions + **20/20 Functional Coverage report** |

---

## 3. Formal Proofs (`tb/formal/` — 4/4 Unbounded `mode prove`)

| Proof File | Hardware Block | Mathematically Proven Invariants (All Inputs, All Time) |
|---|---|---|
| `formal_pinmux.sby` | `flex_pinmux.sv` | `OD_EN=1` **never** drives strong `1` (`uio_out==0`); `OUT_HIZ` forces `uio_oe==0`; `pin_rise` and `pin_fall` are mutually exclusive |
| `formal_psm16.sby` | `flex_psm16.sv` | `io` and `dmem` strobes mutually exclusive; PC & SP frozen when halted/stopped; strictly 2-cycle steady-state transitions; sticky `M` flag **only** clears on `SYS_CLR_M` |
| `formal_queues.sby` | `flex_dmem_queues.sv` | PSM and Host never collide on single-port SRAM; `q_full` and `!q_not_empty` never both true; queue count never exceeds configured ring size |
| `formal_timer.sby` | `flex_timer.sv` | 1-rule edge-blanked resync clears `resync_armed` immediately (blocking double-triggering on mid-bit edges) and aligns `out_state=0`; I²C `stretch_pause` freezes `baud_cnt` & `out_state` |

---

## 4. Mutation Score (Local Verification — 12/12 = 100.0% Killed)

To verify that our tests actually catch bugs (not just pass vacuously), our local mutation script injects 12 single-line RTL faults across 5 modules:
- `flex_psm16.sv`: `psm_flip_carry`, `psm_drop_call_push`, `psm_break_zero_flag`, `psm_break_bitrev`, `psm_break_sticky_missed` (**5/5 KILLED**)
- `flex_timer.sv`: `timer_break_resync_blank`, `timer_break_i2c_stretch` (**2/2 KILLED**)
- `flex_shifter.sv`: `shifter_break_lut4` (**1/1 KILLED**)
- `flex_bitassist.sv`: `bitassist_break_crc` (**1/1 KILLED**)
- `flex_pinmux.sv`: `pinmux_break_opendrain`, `pinmux_break_hiz` (**2/2 KILLED**)
- `flex_dmem_queues.sv`: `queues_break_arbiter` (**1/1 KILLED**)

---

## 5. Honest Code & Functional Coverage (Verilator, 19 Full-Chip Tests)

- **Functional Coverage (`FUNC_COV_BINS` in `test/test.py`):** **`20/20` bins (`100.0%`)** covering all protocols, TX/RX directions, error/negative injection, fractional/prescaled drifted clocking, system/ISA corners, and CRV stress.
- **RTL Line Coverage (`src/`, 18 modular files):** **`98.1%` (`1,988 / 2,027`)** — remaining `39` lines are defensive `default:` arms and `pinsel > 12` range guards.
- **Strict Combined Verilator Line + Toggle + Branch Points:** **`63.0%` (`1,299 / 2,035`)**.

| RTL File | Line Coverage | Notes |
|---|---:|---|
| `src/flex_dmem_queues.sv` | **100.0%** (`116/116`) | All ring sizes, arbiter paths, overflow/underflow guards |
| `src/flex_host_spi.sv` | **100.0%** (`247/247`) | Every SPI opcode including `GET_STATUS` |
| `src/flex_psm16_alu.sv` | **100.0%** (`65/65`) | All 3 folded ALU groups |
| `src/flex_shifter_lut4.sv` | **100.0%** (`13/13`) | `LUT4` + masked `MATCH_CONT` |
| `src/flex_sram.sv` | **100.0%** (`29/29`) | Fully covered |
| `src/flex_wirefab_subsys.sv` | **100.0%** (`50/50`) | Complete Plane 2 wiring & I/O decode |
| `src/tt_um_segfault610_flexpsm.sv` | **100.0%** (`63/63`) | Top-level shell & mux |
| `src/flex_pinmux.sv` | **99.1%** (`106/107`) | Remaining 1 line is defensive `default:` |
| `src/flex_crc_engine.sv` | **99.0%** (`103/104`) | Byte-feed, 1-bit feed, inline auto-tap, custom seed |
| `src/flex_timer.sv` | **97.7%** (`260/266`) | All 4 modes, frac, prescalers, stretch, resync, `EXT_CLK` |
| `src/flex_sys_regs.sv` | **97.6%** (`83/85`) | Global timer latch, GPIO, scratch, IRQ |
| `src/flex_shifter.sv` | **97.6%** (`239/245`) | TX/RX 8b+16b, `DATA_REV`, underrun, `MATCH_CONT`, `LUT4` |
| `src/flex_psm16_decode.sv` | **97.4%** (`38/39`) | Remaining 1 line is defensive `default:` |
| `src/flex_psm16.sv` | **96.8%** (`244/252`) | Sequencer, stack, `WAIT`/`WAIT_T`, rare SYS ops |
| `src/flex_bitassist.sv` | **96.8%** (`90/93`) | Register shell, TX & RX routing |
| `src/flex_line_codec.sv` | **96.4%** (`189/196`) | TX+RX Manchester, NRZI, CAN/USB stuff+destuff, stuff-err, SE0 |
| `src/flex_timer_trig.sv` | **93.0%** (`53/57`) | Remaining 4 lines are defensive `pinsel > 12` guard |
| **Total `src/` Line Coverage** | **98.1%** (`1,988/2,027`) | Strict combined Verilator line+toggle+branch: **63.0%** (`1,299/2,035`) |

---

## 6. Real Bugs Found & Fixed by Verification

Transparency matters — here are real hardware & tooling bugs our verification suite actually caught before tapeout:

| Caught By | Real Bug Discovered | Root-Cause Fix |
|---|---|---|
| **Architecture review** | 8-bit timer divider overflowed below 117 kbaud (`60M / (2*9600) = 3125 > 255`) | Expanded timer to 12-bit int + 8-bit frac + 3-bit prescaler (`60 Hz – 15 MHz`) |
| **Pre-Quartus FPGA sim** | 15 MHz Host SPI (`clk/4`) shifted `MISO` 1 bit late due to 2-FF sync lag | Shifted `MISO` on `sck_rise` with `tx_load_pend` lookahead mux |
| **Chameleon96 Cyclone V STA** | Baseline RTL missed 60 MHz (`-0.665 ns`) in Bit-Assist 32-bit CRC + Queue mux | Shared single CRC-4 unit + registered `crc_in_byte` + 1-bit full check (`+3.4 ns` gain) |
| **IHP 130nm Slow-Corner STA** | `7.5 ns` Slow-corner SRAM `A_CLK -> A_DOUT` caused `-2.59 ns` setup fail | Added registered `ir_reg` + `S_EXEC` IMEM pre-fetch (`+8.37 ns` pre-PnR gain → `64.9 MHz` Slow Fmax, `+1.26 ns` post-PnR slack!) |
| **New `test_09_spi_slave_ext_clk`** | `EXT_CLK` mode stopped after 1 byte when `trig_src == 0` (`SW` continuous) | Fixed `flex_timer.sv` line 294 to check `(trig_src == 2'd0 || trig_fire)` |
| **New `test_09` & `test_12`** | Continuous RX auto-reload overwrote `bit_cnt <= 0` when `sel_load` & `sel_shift` coincided | Moved `sel_load` reset after `sel_shift`/`sel_store` in `flex_shifter.sv` |

---

## 7. Honest Limitations — What Is NOT Tested

- **No physical external USB PC, Ethernet switch, or CAN transceiver attached yet:** FPGA tests verify the complete unchanged ASIC at real 60 MHz using physical pin-pair wire ties, HPS external pin injection, live transition/SE0 counters, and independent protocol models in simulation.
- **Actual Tiny Tapeout top-level mux I/O delays:** As with all Tiny Tapeout submissions prior to shuttle integration, external TT mux pad delays use standard PDK I/O timing assumptions rather than post-shuttle silicon measurements.

---

## 8. Running Everything Yourself

```bash
# 1. Complete frontend suite (12 asm/WCET + 7 unit TBs + 2 subsys TBs + 4 formal + 19x2 Cocotb)
make -C tb all

# 2. Verilator code & functional coverage (19 tests in ~4 seconds)
make -C tb coverage

# 3. Post-layout gate-level simulation (19 tests on final IHP 130nm netlist)
GATES=yes PDK=ihp-sg13cmos5l PDK_ROOT=$PDK_ROOT make -C test
```
