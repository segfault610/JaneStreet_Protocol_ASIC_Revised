# Specification & Vplan — Pin Matrix (`flex_pinmux`) & WireFabric Subsystem (`flex_wirefab_subsys`)

**Modules:** `src/flex_pinmux.sv` (output-centric pin ownership matrix + 2-FF input synchronizers, ports `0xE0..0xFF`), `src/flex_wirefab_subsys.sv` (Plane 2 integrated datapath subsystem: `4×` Shifters + `4×` Timers + Bit-Assist + Pin Matrix).

---

## 1. Plain-English Specification

- **Output-Centric Pin Ownership Matrix (`flex_pinmux.sv`):**
  - Manages all **19 protocol pins**: `P0..P7` (`uio[7:0]` bidirectional / open-drain), `P8..P12` (`ui_in[7:3]` inputs), `P13..P18` (`uo_out[7:2]` outputs).
  - **Conflict-Free by Construction:** Each output pin owns a single 4-bit source selector (`GPIO`, `SH0..3`, `TM0..3`, `ASSIST_P/N`, `LUT0..3`), polarity invert (`OUT_INV`), output enable (`OE_EN`), and open-drain (`OD_EN`).
  - **Open-Drain Safety:** When `OD_EN=1` on `P0..P7`, the pad *never* drives strong `1` (`uio_out = 0`, `uio_oe = oe_en & ~val`).
  - **Input Sync & Events:** 2-FF metastability synchronizers + single-cycle mutually exclusive `pin_rise`/`pin_fall` edge detectors on `P0..P12`, plus 4 programmable `PIN_EV0..3` edge latches (`0xF0..0xF4`).
- **WireFabric Subsystem (`flex_wirefab_subsys.sv`):**
  - Encapsulates all of **Plane 2** (`0x20..0xBF` + `0xE0..0xFF`) with clean inter-block wiring (`tm_shift_rise/fall/load/store -> shifters`, `shifter <-> bitassist`, `pin_sync/rise/fall -> timers/shifters/bitassist`) so the entire datapath plane can be simulated and verified independently of the CPU!

---

## 2. Mini Verification Plan (Vplan)

| ID | Feature / Invariant | Verification Method | Test / Proof | Status |
|---|---|---|---|---|
| **PIN-01** | `OD_EN=1` never drives `uio_out=1`; `OE_EN=0` forces `uio_oe=0`; `pin_rise` and `pin_fall` mutually exclusive | Formal unbounded k-induction | `tb/formal/formal_pinmux.sby` | **PROVED** |
| **PIN-02** | Open-drain pull-low/release, Hi-Z, 2-FF sync, `PIN_EV0..3` rise/fall latches & W1C clear, `OUT_INV`, `SH2`/`TM3`/`LUT0..2` routes | Unit TB + Full-chip | `tb/unit/tb_pinmux.sv`, `test_04`, `test_18` | **PASS (`99.1%` line cov)** |
| **WF-01** | Autonomous Plane 2 integration: 3 Mbaud UART TX→RX loopback (`SH0/TM0 -> P0 -> P1 -> SH1/TM1`) + `LUT4` 16/16 parity (`P8..P11 -> P13`) with zero CPU | Subsystem TB + FPGA image | `tb/subsystems/tb_wirefab_subsys.sv`, `wirefab_shifter_timer.rbf` (`+6.15 ns`) | **PASS (`100.0%` `wirefab` cov)** |
