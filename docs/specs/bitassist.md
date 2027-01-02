# Specification & Vplan — Shared Bit-Assist Unit (`flex_bitassist`)

**Modules:** `src/flex_bitassist.sv` (register shell, I/O ports `0xA0..0xBF`), `src/flex_crc_engine.sv` (parameterized 1–32-bit CRC engine), `src/flex_line_codec.sv` (wire-speed CAN/USB bit-stuffer/destuffer + NRZI / IEEE 802.3 Manchester / USB SE0 codec).

---

## 1. Plain-English Specification

The **Bit-Assist Unit** handles high-speed bit-level math and line coding that would be too slow for an 8-bit CPU loop:

- **Parameterized 1–32-Bit CRC Engine (`flex_crc_engine.sv`):**
  - Supports arbitrary polynomials (`CRC-5`, `CRC-8`, `CRC-15`, `CRC-16`, IEEE 802.3 `CRC-32`), MSB-first or LSB-first shifting, optional XOR-out inversion, and custom seed writes (`0x08..0x0B`).
  - **2-Cycle Byte Feed (`0x0C`):** Registers `crc_in_byte` (breaking the IMEM-to-CRC critical path!) and steps 4 bits/cycle so back-to-back bytes finish every 2 clock cycles (matching PSM-16's 2-cycle instruction pitch).
  - **1-Bit Feed (`0x0D`) & Inline Auto-Tap:** Can feed individual bits (e.g., 11-bit USB tokens) or automatically tap shifted TX/RX shifter bits with zero CPU overhead.
- **Wire-Speed Bit-Stuffer / Destuffer & Line Codec (`flex_line_codec.sv`):**
  - **Bit-Stuffing / Destuffing:** Configurable `stuff_n` (`N=5` both-polarity for CAN 2.0A, `N=6` ones-only for USB 1.1), stalling the TX shifter cleanly on stuff insertion and flagging `stuff_err_r` on RX violation.
  - **Line Modes (`line_mode[1:0]`):** `00` Bypass, `01` NRZI (USB), `10` IEEE 802.3 Manchester (10BASE-T Ethernet, TX half-bit flip + RX mid-bit edge lock with `1.5×` holdoff), `11` Differential.
  - **USB `SE0`:** Hardware differential `SE0` force (`assist_tx_p=0, assist_tx_n=0`) and RX `se0_detect` feeding `assist_ev`.

---

## 2. Mini Verification Plan (Vplan)

| ID | Feature / Invariant | Verification Method | Test / Proof | Status |
|---|---|---|---|---|
| **BA-01** | IEEE 802.3 CRC-32 (`"123456789"` == `0xCBF43926` + 64 KB FPGA soak), USB CRC-16, CAN CRC-15, CRC-8 | Unit TB + Full-chip + FPGA image | `tb/unit/tb_bitassist.sv`, `test_06`, `test_07`, `test_08`, `test_10`, `bitassist_crc.rbf` | **PASS** |
| **BA-02** | 1-bit USB CRC-5 (`0x0D`) + custom seed writes + inline TX auto-tap CRC-8 | Full-chip Cocotb | `test_17_inline_crc_autotap_and_1bit_crc5` | **PASS (`99.0%` `crc` cov)** |
| **BA-03** | 10BASE-T Manchester TX (`P0`) and Manchester RX mid-bit edge decoder | Full-chip Cocotb + FPGA | `test_06`, `test_15_bitassist_manchester_and_nrzi_rx`, `flexpsm_system.rbf` | **PASS** |
| **BA-04** | USB NRZI + `N=6` stuffing/destuffing + `SE0` force & `se0_detect` | Unit TB + Full-chip + FPGA | `tb/unit/tb_bitassist.sv`, `test_07`, `test_15`, `flexpsm_system.rbf` | **PASS** |
| **BA-05** | CAN `N=5` stuffing/destuffing + deliberate RX stuff-error injection & W1C clear | Unit TB + Full-chip + FPGA | `tb/unit/tb_bitassist.sv`, `test_10`, `test_15`, `flexpsm_system.rbf` | **PASS (`96.4%` `codec` cov)** |
