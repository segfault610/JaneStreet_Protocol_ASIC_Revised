# Specification & Vplan — Polymorphic 16-Bit Shifters (`flex_shifter`)

**Modules:** `src/flex_shifter.sv` (double-buffered 8/16-bit TX/RX shifter, instantiated `4×` as `SH0..SH3`), `src/flex_shifter_lut4.sv` (combinational 4-input Look-Up Table & 16-bit masked `MATCH_CONT` comparator).

---

## 1. Plain-English Specification

Each of the four polymorphic shifters (`SH0..SH3`, I/O ports `0x20..0x5F`) reuses the same 16-bit `shiftbuf` and `shiftreg` flip-flops across four modes:

- **`SMOD=01` (RX):** 8- or 16-bit serial-to-parallel receiver with configurable MSB/LSB shift direction, optional Start-bit and Stop/ACK-bit verification, overrun error detection (`err_r`), Bit-Assist RX override (`assist_rx_en`), and simultaneous `sel_shift`/`sel_store`/`sel_load` continuous back-to-back auto-reload.
- **`SMOD=10` (TX):** Double-buffered 8- or 16-bit parallel-to-serial transmitter with optional auto Start/Stop bit injection, Bit-Assist bit-stuffing stall (`assist_tx_stall`), underrun detection (`err_r`), and `buf_loaded` auto-trigger output to timers.
- **`SMOD=11, LUT4_EN=0` (`MATCH_CONT`):** Continuous 16-bit masked shift comparator (`((rx_next ^ match_val) & match_mask) == 0`) for zero-CPU frame-sync / Ethernet SFD (`0x55D5`) / USB SYNC detection.
- **`SMOD=11, LUT4_EN=1` (`LUT4`):** Polymorphic 4-input Look-Up Table using `shiftbuf[15:0]` as the truth table and `match_val[15:0]` as four 4-bit input pin selectors — zero CPU cycles, zero extra flip-flops!
- **Zero-Logic Bit-Reversed Aliases:** Reading/writing `DATA_REV_LO`/`DATA_REV_HI` (`0x4`/`0x5`) reverses bit order purely in wires.

---

## 2. Mini Verification Plan (Vplan)

| ID | Feature / Invariant | Verification Method | Test / Proof | Status |
|---|---|---|---|---|
| **SHF-01** | `LUT4` all 16/16 input truth-table combinations (4-bit parity) | Unit TB + Subsystem TB + Full-chip + FPGA | `tb/unit/tb_shifter.sv`, `tb/subsystems/tb_wirefab_subsys.sv`, `test_08`, `wirefab_shifter_timer.rbf` | **PASS (`100.0%` `lut4` cov)** |
| **SHF-02** | 8-bit & 16-bit TX/RX with Start/Stop framing & bit-reversed aliases | Unit TB + Full-chip | `tb/unit/tb_shifter.sv`, `test_02`, `test_03`, `test_08`, `test_18` | **PASS** |
| **SHF-03** | Continuous 16-bit masked `MATCH_CONT` SFD (`0x55D5`) + continuous back-to-back RX auto-reload | Unit TB + Full-chip | `tb/unit/tb_shifter.sv`, `test_09_spi_slave_ext_clk`, `test_12_eth_rx_sfd_and_bad_crc` | **PASS** |
| **SHF-04** | TX underrun error flag (`err_r`) and shifter soft reset (`sh_soft_rst`) | Full-chip Cocotb | `test_18_sys_regs_pin_events_host_status_and_isa` | **PASS** |
| **SHF-05** | Bit-Assist TX stall (CAN/USB bit-stuffing) and Bit-Assist RX strobe override | Full-chip Cocotb | `test_07`, `test_10`, `test_15_bitassist_manchester_and_nrzi_rx` | **PASS** |
