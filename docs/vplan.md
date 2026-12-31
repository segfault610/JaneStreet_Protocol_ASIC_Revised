# FlexPSM Verification Plan (Vplan)

**Design Under Verification (DUV):** `tt_um_segfault610_flexpsm` (IHP 130nm SG13CMOS5L, 8×4 tiles, 60 MHz)  
**Toolchain:** Verilator 5.x, Icarus Verilog 14, Cocotb 2.x, SymbiYosys (`sby` + Z3), Yosys, Quartus Lite 20.1 (Chameleon96 Cyclone V SoC-FPGA), LibreLane (IHP SG13CMOS5L), `flexasm` + `flexcheck` + `flexsim`.

---

## 1. Verification Strategy & Layers

FlexPSM is verified across **seven independent, mutually reinforcing layers** so that architectural bugs, cycle-timing mismatches, open-drain electrical faults, SRAM arbitration races, FPGA hardware issues, and physical synthesis/netlist defects are caught before tapeout:

| Layer | Methodology | Tools | Scope & Exit Criteria |
|---|---|---|---|
| **L1. Static Compile-Time Proof** | CFG-based exact WCET analysis (`WCET = 2 × max_path`) & resource conflict checking | `tools/flexasm.py` (`flexcheck`) | 100% of `.fpsm` programs pass `@budget`, zero pin/shifter/timer conflicts, call-stack depth ≤ 8 |
| **L2. Differential Golden Model** | Cycle-for-cycle, register-for-register, flag-for-flag lockstep equivalence against independent Python model | `tools/flexsim.py` + `tb/unit/tb_psm16_diff.sv` | ≥ 50 randomized + directed programs (≥ 15,000 cycles), **0 mismatches** |
| **L3. Formal Verification** | Unbounded mathematical proof by **k-induction (`mode prove`)** | SymbiYosys (`sby`) + Z3 SMT solver | 3/3 formal proofs pass (`formal_pinmux`, `formal_psm16`, `formal_queues`) with 0 counterexamples |
| **L4. Unit & Mutation Testing** | Directed block verification + deliberate RTL fault injection | `tb/unit/tb_datapath.sv`, `tb/unit/mutate.py` | 100% block tests pass; **100% mutation kill rate (6/6 mutants killed)** |
| **L5. Full-Chip Protocol Suite (RTL + IHP SRAMs)** | End-to-end chip-level verification via Host SPI + physical pins (`ui_in`, `uo_out`, `uio`) | Cocotb + Icarus & Verilator (`test/test.py`, `MACROS=1`) | 8/8 full-chip protocol tests pass identically on Generic SRAM and foundry `RM_IHPSG13_1P_1024x16` models; Verilator code coverage collected |
| **L6. Hardware-in-the-Loop FPGA Soak** | Unchanged chip RTL running live at **60 MHz** on Chameleon96 (Cyclone V `5CSEBA6U19I7`) | Quartus Lite 20.1 + `fpga/run_board.py` | Positive timing slack at 60 MHz; multi-second continuous random traffic soak across UART, SPI, Ethernet, USB, Custom/LUT4 with **0 byte errors** |
| **L7. Physical & Gate-Level Sign-Off** | Post-P&R netlist simulation with IHP stdcells + IHP SRAM models + KLayout DRC/LVS/Precheck | LibreLane + `GATES=yes make` + Tiny Tapeout Precheck | 0 DRC, 0 LVS, 0 setup/hold violations (slow 1.08V 125°C & fast 1.32V -55°C), 8/8 `GATES=yes` tests pass |

---

## 2. Requirements-to-Verification Traceability Matrix (Vplan)

### 2.1 Plane 1 — PSM-16 Control Core (`src/flex_psm16.sv`)

| ID | Feature / Invariant | Verification Method | Test / Proof Reference | Target |
|---|---|---|---|---|
| `VP-CORE-01` | All 10 `ALU_IMM` & `ALU_REG` ops (`LOAD..CMP`) + Z/C flags | Differential golden model + Mutation | `tb_psm16_diff.sv`, `mutate.py` (`psm_flip_carry`, `psm_break_zero_flag`) | 100% cycle-exact |
| `VP-CORE-02` | All 15 Shift/Rotate/Unary ops (`SL0..RR`, `SWAP`, `BITREV`, `NOT`, `INC`, `DEC`) | Differential golden model + Mutation + Full-chip | `tb_psm16_diff.sv`, `mutate.py` (`psm_break_bitrev`), `test_08` | 100% cycle-exact |
| `VP-CORE-03` | Strictly 2-cycle T-state (`S_FETCH`/`S_LD_WB` → `S_EXEC`) incl. overlapped DMEM `LD` | Formal k-induction + Differential | `formal_psm16.sby`, `tb_psm16_diff.sv` | Proven unbounded |
| `VP-CORE-04` | 8-deep Hardware Call Stack (`CALL`/`RET` conditional & unconditional) | Differential + Mutation | `tb_psm16_diff.sv`, `mutate.py` (`psm_drop_call_push`) | 100% pass |
| `VP-CORE-05` | Halt/Stop safety (PC & SP frozen when `!run` or `halted`) | Formal k-induction | `formal_psm16.sby` | Proven unbounded |
| `VP-CORE-06` | Zero-jitter `WAIT` / `WAIT_T` and sticky `MISSED` deadline flag (`CLR_M` only clears) | Formal k-induction + Full-chip protocols | `formal_psm16.sby`, `test_02..test_08` | Proven unbounded |
| `VP-CORE-07` | I/O vs DMEM Queue bus mutual exclusion (`!(io && q)`) | Formal k-induction | `formal_psm16.sby` | Proven unbounded |

### 2.2 Plane 2A — Dual-Mode Fractional Timers (`src/flex_timer.sv`)

| ID | Feature / Invariant | Verification Method | Test / Proof Reference | Target |
|---|---|---|---|---|
| `VP-TM-01` | `DUAL_BAUD_BIT` 12-bit int + 8-bit frac + 3-bit prescaler (60 Hz – 15 MHz) | Full-chip UART (1–3 Mbaud), SPI (5 MHz), I²C (400 kHz), Eth (10 MHz), USB (1.5 MHz) | `test_02`, `test_03`, `test_04`, `test_05`, `test_06`, `test_07` | < 0.5% baud error |
| `VP-TM-02` | `EXT_PIN_CLK` external clock edge stepping | Unit test (`MATCH_CONT` clocked externally) | `tb_datapath.sv` | 100% pass |
| `VP-TM-03` | `CHAIN` mode (enable/disable tracks parent timer for zero-CPU SPI `CS_n`) | Full-chip SPI Master & UART-SPI Bridge | `test_03`, `test_05` | CS_n idles high, frames 8 clocks |
| `VP-TM-04` | `STRETCH_EN` Pin-Matches-Output I²C clock stretching | Unit test + Full-chip 120-cycle slave stretch | `tb_datapath.sv`, `test_04` | Zero lost SCL edges |
| `VP-TM-05` | `DEADLINE_16` periodic / one-shot timing | Full-chip I²C START/STOP + USB 2-bit SE0 EOP | `test_04`, `test_07` | Exact cycle delay |

### 2.3 Plane 2B — Polymorphic 16-Bit Shifters (`src/flex_shifter.sv`)

| ID | Feature / Invariant | Verification Method | Test / Proof Reference | Target |
|---|---|---|---|---|
| `VP-SH-01` | 8-bit & 16-bit double-buffered TX/RX with LSB/MSB ordering | Full-chip UART, SPI, Ethernet 16b, Custom 16b | `test_02`, `test_03`, `test_06`, `test_08` | 0 bit errors |
| `VP-SH-02` | Auto Start/Stop bit injection & stop/ACK capture (`STOP_BIT_VAL`) | Full-chip UART (8N1) & I²C (8 data + 9th ACK/NACK) | `test_02`, `test_04`, `test_05` | Detects ACK & NACK |
| `VP-SH-03` | `MATCH_CONT` 16-bit masked continuous hardware pattern detection | Unit test (Ethernet SFD `0x55D5`) | `tb_datapath.sv` | Exact match cycle |
| `VP-SH-04` | Polymorphic `LUT4` mode (16-bit `SHIFTBUF` truth table over 4 pins) | Unit test (16/16 inputs) + Full-chip autonomous P8..P11 → P13 | `tb_datapath.sv`, `test_08` | 16/16 truth-table match |

### 2.4 Plane 2C — Shared Bit-Assist Unit (`src/flex_bitassist.sv`)

| ID | Feature / Invariant | Verification Method | Test / Proof Reference | Target |
|---|---|---|---|---|
| `VP-BA-01` | Parameterized CRC (CRC-8, CRC-15, CRC-16, IEEE 802.3 CRC-32) | Unit test (`"123456789"` → `0xCBF43926`) + Full-chip + Mutation | `tb_datapath.sv`, `test_06`, `test_07`, `test_08`, `mutate.py` | Bit-exact match |
| `VP-BA-02` | IEEE 802.3 Manchester 10 Mbit/s line codec (`manch_div=3` @ 60 MHz) | Full-chip 10BASE-T Ethernet | `test_06` | Active transitions + FCS match |
| `VP-BA-03` | USB Low-Speed NRZI + N=6 ones-only bit-stuffer + differential `SE0` EOP | Full-chip USB LS (`0xFF` triggers stuffing + 80-cyc SE0) | `test_07` | CRC-16 + SE0 verified |
| `VP-BA-04` | CAN 2.0A N=5 both-polarity bit-stuffer + CRC-15 (`0x4599`) | Assembler/WCET + FPGA soak | `programs/can_node.fpsm` | Clean assembly & CRC-15 |

### 2.5 Memory, Queues, Pin Matrix, and Host SPI

| ID | Feature / Invariant | Verification Method | Test / Proof Reference | Target |
|---|---|---|---|---|
| `VP-Q-01` | 8 virtual ring queues in 2 KB SRAM; zero overflow / underflow | Formal k-induction + Full-chip | `formal_queues.sby`, `test_01..test_08` | Proven unbounded |
| `VP-Q-02` | Zero-stall arbitration between PSM `LD`/`ST` and live Host SPI bursts | Formal k-induction + Full-chip + FPGA soak | `formal_queues.sby`, `test_02..test_08`, `fpga/run_board.py` | Proven mutually exclusive |
| `VP-PM-01` | Open-drain invariant (`OD_EN=1` NEVER drives strong `1`) | Formal k-induction + Full-chip monitor + Mutation | `formal_pinmux.sby`, `test_04`, `mutate.py` | Proven unbounded |
| `VP-PM-02` | Hi-Z safety (`OUT_HIZ` → `uio_oe=0`) & mutual exclusion of rise/fall | Formal k-induction | `formal_pinmux.sby` | Proven unbounded |
| `VP-HOST-01` | Host SPI Mode 0 (`GET_ID`, `GET_STATUS`, `SET_CTRL`, `IMEM`/`DMEM` R/W, `Q` push/pop, `IO` peek/poke) | Full-chip RTL + `MACROS=1` + FPGA + Gate-Level | `test_01`, `fpga/sim/`, `fpga/run_board.py` | 100% pass up to 15 MHz SPI |

---

## 3. Sign-Off Verification Results Summary

| Layer | Status | Measured Sign-Off Result |
|---|---|---|
| **L1. Static Compile-Time Proof (`flexasm`/`flexcheck`)** | **PASS** | 8/8 firmware programs assemble (5.1%–9.9% IMEM) and pass all `@budget` WCET contracts |
| **L2. Differential Golden Model (`tb_psm16_diff.sv`)** | **PASS** | 50 randomized + directed programs (15,000 cycles), **0 mismatches** |
| **L3. Formal Verification (`sby` + Z3, `mode prove`)** | **PASS** | 3/3 unbounded k-induction proofs (`formal_pinmux`, `formal_psm16`, `formal_queues`), 0 counterexamples |
| **L4. Unit & Mutation Testing (`tb_datapath.sv`, `mutate.py`)** | **PASS** | CRC-32 `0xCBF43926`, LUT4 16/16, I²C stretch, `MATCH_CONT`; **6/6 mutants killed (100.0%)** |
| **L5. Full-Chip Protocol Suite (`test/test.py`)** | **PASS** | **8/8 PASS** on Generic SRAM, **8/8 PASS** on IHP Foundry SRAM (`MACROS=1`), **8/8 PASS** on Verilator (`84.6%` line/point coverage) |
| **L6. Chameleon96 Cyclone V 60 MHz Hardware** | **PASS** | 4/4 standalone `.rbf` bitstreams (`psm16_core`, `bitassist_crc`, `wirefab_shifter_timer`, `flexpsm_system`) + 4/4 standalone on-board C tests PASS + 10 s live soak (191 KB+ random traffic, 709K+ Ethernet edges, 123K+ USB SE0 cycles, 0 errors) |
| **L7. IHP 130nm `sg13cmos5l` Physical & Gate-Level Sign-Off** | **PASS** | **63.09 MHz Slow (`+0.809 ns`) / 101.83 MHz Typ (`+6.840 ns`) / 153.43 MHz Fast (`+9.032 ns`)**; **0 setup & 0 hold violations** across all 3 corners; **0 routing DRC**, **0 antenna**, **0 LVS**, **Tiny Tapeout KLayout Precheck PASS**, **8/8 post-layout `GATES=yes` Cocotb PASS**; 39.5% total util (`30.3%` stdcell, 23,873 cells + 2 SRAMs), `10.26 mW` |

---

## 4. Running Verification Locally & in CI

```bash
# 1. Complete frontend suite (flexasm/flexcheck + unit/diff + formal + mutation + Cocotb RTL & IHP SRAMs)
make -C tb all

# 2. Verilator code coverage (line + toggle + branch)
make -C tb coverage

# 3. Post-layout gate-level verification (run automatically by GitHub Actions gds.yaml)
GATES=yes PDK=ihp-sg13cmos5l PDK_ROOT=$PDK_ROOT make -C test
```
