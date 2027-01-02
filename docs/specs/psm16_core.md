# Specification & Vplan — PSM-16 Control Core (`flex_psm16`)

**Modules:** `src/flex_psm16.sv` (sequencer + regfile + stack), `src/flex_psm16_decode.sv` (combinational decoder + branch condition evaluator), `src/flex_psm16_alu.sv` (folded 3-group 8-bit ALU).

---

## 1. Plain-English Specification

The **PSM-16** is a tiny, completely deterministic 8-bit control processor that coordinates packet framing, protocol state machines, and queue movement while the WireFabric handles bit-level timing at 60 MHz.

- **Execution Model:** Strictly **2 clock cycles per non-WAIT instruction** (`30 MIPS` at 60 MHz), using a 2-phase `S_FETCH -> S_EXEC` T-state machine with zero pipeline hazards and zero branch misprediction penalties.
- **Registered `ir_reg` Pre-Fetch:** During `S_EXEC`, the core pre-computes `exec_next_pc` and starts reading `IMEM[exec_next_pc]`, latching it into `ir_reg[15:0]` on the edge entering `S_EXEC`. This decouples the 7.5 ns Slow-corner IHP SRAM read time from the ALU and I/O bus while keeping steady-state throughput at 2 cycles/instruction (including single-port DMEM `LD` via `S_LD_WB` overlapped fetch).
- **Architectural State:**
  - `8 × 8-bit` general-purpose registers (`r0..r7`), `10-bit` PC (`1024` instructions), `8-deep × 10-bit` hardware call stack (`sp`).
  - `4` status flags: `Z` (Zero), `C` (Carry/Borrow/Parity), `E` (Early-wake on `WAIT_T`), `M` (Sticky Missed-Deadline flag, cleared *only* by `CLR_M`).
- **Submodules:**
  - `flex_psm16_decode.sv`: Decodes `ir_reg[15:0]` into instruction class flags (`is_alu_imm`, `is_alu_reg`, `is_io_imm`, `is_io_ind`, `is_dmem_op`, `is_wait_op`, `is_shift_op`, `is_jump`, `is_call`, `is_ret_sys`) and evaluates the 8 branch conditions (`ALWAYS`, `Z`, `NZ`, `C`, `NC`, `E`, `NE`, `M`).
  - `flex_psm16_alu.sv`: Pure combinational 3-group ALU — Group 1 Logic (`LOAD`, `AND`, `OR`, `XOR`, `TEST` odd-parity), Group 2 single shared 8-bit adder (`ADD`, `ADDC`, `SUB`, `SUBC`, `CMP`, `INC`, `DEC`), Group 3 Shift/Rotate/Unary (`SL*`, `SR*`, `RL`, `RR`, `SWAP`, `BITREV`, `NOT`).

---

## 2. Mini Verification Plan (Vplan)

| ID | Feature / Invariant | Verification Method | Test / Proof | Status |
|---|---|---|---|---|
| **PSM-01** | All ALU logic, arithmetic, carry/borrow, shift, rotate, `SWAP`, `BITREV`, `INC`/`DEC` ops | Directed unit TB | `tb/unit/tb_psm16_alu.sv` | **PASS (`100.0%` line cov)** |
| **PSM-02** | Mutual exclusion of `io_re`/`io_we` and `q_ld`/`q_st`; PC/SP frozen when `!run` or `halted` | Formal unbounded k-induction | `tb/formal/formal_psm16.sby` | **PROVED** |
| **PSM-03** | Strictly 2-cycle steady-state T-state transition once prefetched | Formal unbounded k-induction | `tb/formal/formal_psm16.sby` | **PROVED** |
| **PSM-04** | Sticky `MISSED` (`M`) flag latches on late `WAIT_T` and clears *only* on `SYS_CLR_M` | Formal + Negative full-chip test | `tb/formal/formal_psm16.sby`, `test_13_missed_deadline_negative` | **PROVED + PASS** |
| **PSM-05** | Rare SYS/flag ops (`NOP`, `SET_C/CLR_C`, `SET_E/CLR_E`, `SET_IRQ`, `HALT`, indirect `IN/OUT (rY)`, conditional `CALL/RET` not-taken) | Full-chip Cocotb | `test_18_sys_regs_pin_events_host_status_and_isa` | **PASS** |
| **PSM-06** | Cycle-exact register/flag equivalence vs golden model + live 60 MHz FPGA | Subsystem TB + FPGA image | `tb/subsystems/tb_control_mem_subsys.sv`, `psm16_core.rbf` (`+5.33 ns`) | **PASS** |
