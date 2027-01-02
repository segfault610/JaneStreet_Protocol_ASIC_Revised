# Specification & Vplan — Dual-Mode Fractional Timers (`flex_timer`)

**Modules:** `src/flex_timer.sv` (4-mode timer FSM & registers, instantiated `4×` as `TM0..TM3`), `src/flex_timer_trig.sv` (combinational pin/edge selector, prescaler mask, trigger mux, I²C stretch detector, and fractional baud math).

---

## 1. Plain-English Specification

Each of the four identical WireFabric timers (`TM0..TM3`, I/O ports `0x60..0x9F`) generates precise wire timing without CPU polling:

- **Four Operating Modes (`TMOD[1:0]`):**
  - `00 = OFF`: Disabled, outputs `idle_out ^ out_pol`.
  - `01 = DUAL_BAUD_BIT` (or `EXT_PIN_CLK` when `CTL[2]=1`): 12-bit integer divider + 8-bit fractional accumulator + 3-bit prescaler (`÷1..÷128`) + 8-bit edge counter (`0xFF` = free-running). Emits 1-cycle `tm_load_pulse`, `tm_shift_rise`, `tm_shift_fall`, and `tm_store_pulse` strobes to shifters.
  - `10 = DUAL_PWM`: Asymmetric pulse generator (`CMP_LO` = high ticks, `CMP_HI` = low ticks) for 1-wire pulse protocols like WS2812 RGB LEDs.
  - `11 = DEADLINE_16`: 16-bit countdown / periodic tick timer with sticky `missed_r` flag if a tick fires before the previous `flag_r` was cleared.
- **Protocol-Agnostic Hardware Primitives:**
  - **Chaining (`CTL[6]`):** Mirrors parent timer `tm_active` (zero-CPU SPI `CS_n`).
  - **I²C Pin-Matches-Output Stretch (`CTL[4]`):** Pauses `baud_cnt` and `out_state` whenever driving released open-drain `1` while the external slave holds the pin low.
  - **One-Rule Edge-Blanked Clock Recovery (`CTL[5]`):** On the first selected pin edge after a sample tick, snaps `baud_cnt <= div12`, `out_state <= 0`, and clears `resync_armed <= 0` until the next sample tick (works for UART/CAN NRZ, USB NRZI, and ignores mid-bit Manchester trap edges).

---

## 2. Mini Verification Plan (Vplan)

| ID | Feature / Invariant | Verification Method | Test / Proof | Status |
|---|---|---|---|---|
| **TMR-01** | I²C clock-stretch pause freezes `baud_cnt` & `out_state` and resumes cleanly without losing edges | Formal k-induction + Unit TB + Full-chip I²C | `tb/formal/formal_timer.sby`, `tb/unit/tb_timer.sv`, `test_04_i2c_master_with_clock_stretch` | **PROVED + PASS** |
| **TMR-02** | Edge-blanked resync clears `resync_armed`, aligns `out_state=0`, and ignores mid-bit trap edges | Formal k-induction + Unit TB + Drifted UART | `tb/formal/formal_timer.sby`, `tb/unit/tb_timer.sv`, `test_16_fractional_baud_prescaler_and_resync` | **PROVED + PASS** |
| **TMR-03** | Fractional divider (`reg_frac != 0`) and all prescalers (`÷2..÷128`) under ±3% clock drift | Full-chip Cocotb | `test_16_fractional_baud_prescaler_and_resync` | **PASS** |
| **TMR-04** | `DUAL_PWM` exact high/low pulse widths (`400 ns` / `800 ns` WS2812 ±1 cyc) | Unit TB + Full-chip + FPGA | `tb/unit/tb_timer.sv`, `test_11_ws2812_led_pwm_timing`, `flexpsm_system.rbf` | **PASS** |
| **TMR-05** | `EXT_CLK` slave mode continuous auto-reload (`trig_src==0` and `SH0_FLAG` trigger) | Unit TB + Full-chip SPI Slave | `tb/unit/tb_timer.sv`, `test_09_spi_slave_ext_clk` | **PASS** |
| **TMR-06** | `DEADLINE_16` sticky missed flag & `CHAIN` auto `CS_n` | Unit TB + Full-chip | `tb/unit/tb_timer.sv`, `test_03_spi_master_loopback`, `test_13_missed_deadline_negative` | **PASS** |
