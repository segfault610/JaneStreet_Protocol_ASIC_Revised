# FlexPSM Modular Specifications & Verification Plans (`docs/specs/`)

Every modularized hardware block, subsystem, and the top-level ASIC has its own plain-English **Specification & Mini-Vplan** document below so you can inspect, understand, and verify each piece independently.

| Level | Document | RTL Modules Covered | Primary Testbenches & Proofs | Verilator Line Cov |
|---|---|---|---|---:|
| **Block** | [psm16_core.md](psm16_core.md) | `flex_psm16.sv`, `flex_psm16_decode.sv`, `flex_psm16_alu.sv` | `tb/unit/tb_psm16_alu.sv`, `tb/formal/formal_psm16.sby`, `test/test.py` (`test_13`, `test_18`) | **96.8%–100%** |
| **Block** | [timers.md](timers.md) | `flex_timer.sv`, `flex_timer_trig.sv` | `tb/unit/tb_timer.sv`, `tb/formal/formal_timer.sby`, `test/test.py` (`test_04`, `test_09`, `test_11`, `test_16`) | **93.0%–97.7%** |
| **Block** | [shifters.md](shifters.md) | `flex_shifter.sv`, `flex_shifter_lut4.sv` | `tb/unit/tb_shifter.sv`, `test/test.py` (`test_02`, `test_03`, `test_08`, `test_12`, `test_18`) | **97.6%–100%** |
| **Block** | [bitassist.md](bitassist.md) | `flex_bitassist.sv`, `flex_crc_engine.sv`, `flex_line_codec.sv` | `tb/unit/tb_bitassist.sv`, `test/test.py` (`test_06`, `test_07`, `test_10`, `test_15`, `test_17`) | **96.4%–99.0%** |
| **Block / Subsys** | [memory_and_host.md](memory_and_host.md) | `flex_dmem_queues.sv`, `flex_sram.sv`, `flex_host_spi.sv`, `flex_sys_regs.sv` | `tb/unit/tb_dmem_queues.sv`, `tb/unit/tb_host_spi.sv`, `tb/subsystems/tb_control_mem_subsys.sv`, `tb/formal/formal_queues.sby`, `test/test.py` (`test_01`, `test_14`, `test_18`) | **97.6%–100%** |
| **Block / Subsys** | [pinmux_and_wirefab_subsys.md](pinmux_and_wirefab_subsys.md) | `flex_pinmux.sv`, `flex_wirefab_subsys.sv` | `tb/unit/tb_pinmux.sv`, `tb/subsystems/tb_wirefab_subsys.sv`, `tb/formal/formal_pinmux.sby`, `test/test.py` (`test_04`, `test_18`) | **99.1%–100%** |
| **Top System** | [top_system.md](top_system.md) | `tt_um_segfault610_flexpsm.sv` (complete ASIC) | `test/test.py` (**19/19** RTL, `MACROS=1`, Verilator, `GATES=yes`), Chameleon96 FPGA (`9/9` live hardware tests) | **100.0% top (`98.1%` total `src/`)** |
