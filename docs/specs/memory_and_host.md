# Specification & Vplan — Memory, Queue Engine, Host SPI & System Regs

**Modules:** `src/flex_dmem_queues.sv` (8 virtual ring queues + zero-stall arbiter), `src/flex_sram.sv` (Generic / IHP foundry SRAM wrapper), `src/flex_host_spi.sv` (Mode 0 Host SPI target), `src/flex_sys_regs.sv` (System/GPIO/Global-Timer/IRQ regs, ports `0x00..0x1F`).

---

## 1. Plain-English Specification

This subsystem forms the **Control & Memory Plane** backbone that connects an external host MCU/FPGA to the PSM-16 core and the 2 foundry SRAM macros (`RM_IHPSG13_1P_1024x16_c2_bm_bist`):

- **DMEM Virtual Ring Queues (`flex_dmem_queues.sv`, ports `0xC0..0xDF`):**
  - Partitions a single 2 KB single-port SRAM into `8` independent hardware FIFO rings (`Q0..Q7`, default `8 × 256 B`, reconfigurable `16 B..2048 B` in `64 B` blocks).
  - **Zero-Stall Arbitration:** PSM-16 accesses DMEM at most 1 out of every 2 clock cycles and always wins immediately; Host SPI gets a guaranteed slot on the next cycle (`≤ 1` cycle wait, `0` protocol stalls).
  - **Hardware Safety Guards:** Pushes to a full ring drop cleanly without wrapping over unread bytes; pops from an empty ring keep occupancy at `0`.
- **Host SPI Target (`flex_host_spi.sv`):**
  - Mode 0 SPI slave (up to 15 MHz @ 60 MHz sysclk) on `ui_in[2:0]` / `uo_out[0]`: `GET_ID` (`0x00` -> `"FPSM"`), `GET_STATUS` (`0x01`), `SET_CTRL` (`0x02`), `WRITE_IMEM`/`READ_IMEM` (`0x10`/`0x11`), live `PUSH_QUEUE`/`POP_QUEUE` (`0x20|q`/`0x30|q`), `GET_QCOUNTS` (`0x40`), raw DMEM (`0x50`/`0x51`), and halted I/O peek/poke (`0x60`/`0x61`).
- **System & GPIO Registers (`flex_sys_regs.sv`, ports `0x00..0x1F`):**
  - 24-bit free-running `global_timer` with atomic upper-16b latch on `0x04` read, `GPIO_OUT`/`OE`/`SET`/`CLR`, 8 scratchpad bytes (`0x10..0x17`), and masked `host_irq` combining `q1_ne`, sticky `MISSED`, and firmware `SET_IRQ`.

---

## 2. Mini Verification Plan (Vplan)

| ID | Feature / Invariant | Verification Method | Test / Proof | Status |
|---|---|---|---|---|
| **MEM-01** | PSM and Host never collide on single-port DMEM SRAM; `q_full` and `!q_not_empty` mutually exclusive; count ≤ ring size | Formal unbounded k-induction | `tb/formal/formal_queues.sby` | **PROVED** |
| **MEM-02** | 16 B ring overflow guard (20→16 B intact), empty pop underflow guard, and simultaneous PSM/Host collision | Unit TB + Full-chip + FPGA | `tb/unit/tb_dmem_queues.sv`, `test_14_queue_backpressure_and_overflow_guard`, `flexpsm_system.rbf` | **PASS (`100.0%` line cov)** |
| **MEM-03** | Host SPI `GET_ID`, `GET_STATUS`, `SET_CTRL`, `WRITE/READ_IMEM`, `PUSH/POP_QUEUE`, raw DMEM, I/O peek/poke | Unit TB + Subsystem TB + Full-chip | `tb/unit/tb_host_spi.sv`, `tb/subsystems/tb_control_mem_subsys.sv`, `test_01`, `test_18` | **PASS (`100.0%` line cov)** |
| **MEM-04** | 24-bit `global_timer` atomic latch, `GPIO_SET`/`CLR`/`HI`, `IRQ_CFG` mask, `SET_IRQ` | Full-chip Cocotb | `test_18_sys_regs_pin_events_host_status_and_isa` | **PASS (`97.6%` line cov)** |
| **MEM-05** | Exact equivalence between Generic SRAM and IHP Foundry `RM_IHPSG13_1P_1024x16_c2_bm_bist` behavioral models | Full-chip `MACROS=1` + `GATES=yes` | `test/test.py` (`19/19` Generic + `MACROS=1`) | **PASS (`100.0%` `sram` cov)** |
