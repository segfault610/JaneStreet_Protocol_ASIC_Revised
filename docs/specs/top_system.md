# Specification & Vplan — Top-Level ASIC (`tt_um_segfault610_flexpsm`)

**Module:** `src/tt_um_segfault610_flexpsm.sv` (Tiny Tapeout IHP 130nm `sg13cmos5l`, `8×4` tiles, `60 MHz`).

---

## 1. Plain-English System Specification

`tt_um_segfault610_flexpsm` is the complete top-level ASIC shell connecting:
1. **Control & Memory Plane:** `u_core` (`flex_psm16`), `u_imem` (`flex_imem` → `u_imem.u_macro`), `u_queues` (`flex_dmem_queues` → `u_queues.u_dmem.u_macro`), `u_sys_regs` (`flex_sys_regs`), and `u_host_spi` (`flex_host_spi`).
2. **Wire-Speed Datapath Plane:** `u_wirefab` (`flex_wirefab_subsys` = `4×` Shifters + `4×` Timers + Bit-Assist + Pin Matrix).
3. **Tiny Tapeout Pinout:**
   - `ui_in[2:0]`: Host SPI `sck`, `cs_n`, `mosi`; `ui_in[7:3]`: Protocol inputs `P8..P12`.
   - `uo_out[0]`: Host SPI `miso`; `uo_out[1]`: `host_irq`; `uo_out[7:2]`: Protocol outputs `P13..P18`.
   - `uio[7:0]`: Bidirectional / open-drain protocol pins `P0..P7`.

### Physical & Silicon Targets (IHP 130nm `sg13cmos5l`, `8×4` Tiles)
- **Clock Target:** `60 MHz` (`16.667 ns` period); signed off at **`64.25 MHz` Slow (`1.08 V, 125°C`) / `103.46 MHz` Typ / `157.04 MHz` Fast** on GitHub Actions LibreLane (`53161086917`).
- **Hard Macros:** Exactly `2× RM_IHPSG13_1P_1024x16_c2_bm_bist` (`u_imem.u_macro` + `u_queues.u_dmem.u_macro`).
- **Manufacturability:** `0` setup/hold violations, `0` routing DRCs, `0` antenna violations, `0` Netgen LVS errors, Tiny Tapeout KLayout Precheck PASS.

---

## 2. System-Level Verification Plan (Vplan)

| Verification Layer | Scope | Target | Result |
|---|---|---|---|
| **Static Lint & WCET** | Verilator `-Wall` (Generic + IHP Blackbox) + `flexcheck @budget` on all 12 `.fpsm` programs | 0 warnings, 12/12 PASS | **PASS** |
| **Per-Block Unit TBs** | `tb/unit/tb_{psm16_alu,timer,shifter,bitassist,dmem_queues,pinmux,host_spi}.sv` | 7/7 PASS | **PASS** |
| **Per-Subsystem TBs** | `tb/subsystems/tb_{wirefab_subsys,control_mem_subsys}.sv` | 2/2 PASS | **PASS** |
| **Formal Proofs** | `tb/formal/formal_{pinmux,psm16,queues,timer}.sby` (SymbiYosys + Z3 `mode prove`) | 4/4 PROVED | **PROVED** |
| **Full-Chip Cocotb + CRV** | `test/test.py` (`19` tests: 12 protocols, error injection, negative tests, Constrained-Random Verification) across Generic SRAM, IHP `MACROS=1`, Verilator, and Post-Layout `GATES=yes` | 19/19 PASS, `≥ 95%` line cov, `100%` func cov | **19/19 PASS, `98.1%` `src/` line cov, `20/20` (`100%`) func cov** |
| **Live 60 MHz SoC-FPGA** | Chameleon96 Cyclone V (`flexpsm_system.rbf` + 3 subsystem `.rbf`s + standalone C tests) | All 4 images + 9/9 system tests PASS | **PASS (`+2.04 ns` Slow 100°C, 0 errors)** |
| **Physical Sign-Off** | GitHub Actions `gds.yaml` (`gds` + `precheck` + `gl_test` + Camo-safe 2D/3D `viewer`) | 4/4 jobs green | **PASS (`64.25 MHz` Slow, Precheck PASS, LVS/Antenna PASS)** |
