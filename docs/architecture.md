# FlexPSM Hardware Architecture Specification

*New to computer architecture or protocols? Read [Start Here](start_here.md) first for plain-English definitions.*

FlexPSM is a **general-purpose programmable protocol emulator ASIC** designed for the IHP 130nm `sg13cmos5l` Tiny Tapeout shuttle (**8×4 tiles**, **60 MHz**, **2 foundry SRAM macros**). No specific protocol (UART, SPI, I²C, CAN, USB, Ethernet, WS2812) is hardcoded in silicon — every protocol is a small text program (`.fpsm`) loaded into SRAM after power-up.

---

## 1. High-Level Block Diagram

FlexPSM uses a clean, **strictly layered Two-Plane architecture** with no messy bidirectional crossbars:

```mermaid
flowchart TB
    subgraph HOST["Host & Foundry SRAM Layer (Only 2 Identical 2 KB SRAM Macros)"]
        SPI["Host SPI Target\nMode 0 up to 15 MHz\nui[2:0], uo[1:0]"]
        IMEM["IMEM SRAM (Macro 1)\n1024 x 16-bit\nFirmware + init_fabric"]
        DMEM["DMEM Queue Engine (Macro 2)\n2048 x 8-bit · 8 Ring Queues (Q0..Q7)\nZero-Stall PSM/Host Arbiter"]
    end

    subgraph CTRL["Plane 1: PSM-16 Control Core (The Brain — 2 Cycles/Instr, Hazard-Free)"]
        CORE["PSM-16 State Machine\n8 x 8-bit Regs · Single 8-bit Adder ALU\n10-bit PC · 8-Deep Call Stack\nRegistered IR Pre-Fetch · Zero-Jitter WAIT / WAIT_T (M flag)"]
    end

    BUS["Unified 256-Port 8-bit Synchronous I/O Bus (0x00..0xFF)"]

    subgraph DATA["Plane 2: Autonomous 60 MHz WireFabric (The Hands)"]
        TM["4x Fractional Timers (TM0..TM3)\n12b Int + 8b Frac + Prescaler\nEXT_CLK · PWM · DEADLINE · I2C Stretch · 1-Rule Clock Recovery"]
        SH["4x Polymorphic 16-bit Shifters (SH0..SH3)\nDouble-Buf TX/RX · Auto Start/Stop/ACK\nMATCH_CONT Pattern Detector · LUT4 Glue Logic"]
        BA["Shared Bit-Assist Unit\n1..32-bit CRC (4b/cyc) · CAN/USB Bit-Stuff\nNRZI & 10BASE-T Manchester · Differential SE0"]
    end

    PM["Output-Centric Pin Matrix & 2-FF Synchronizers\n19 Protocol Pins: uio[7:0] (Bidir/OD), ui[7:3] (In), uo[7:2] (Out)\nOpen-Drain & Mutual Exclusion Proven Formally"]

    SPI -->|"Load/Read (halted)"| IMEM
    SPI <-->|"Live Push/Pop/Raw"| DMEM
    SPI -->|"Run/Halt/Reset/IRQ"| CORE
    IMEM -->|"ir_reg[15:0]"| CORE
    CORE <-->|"LD/ST Q[0..7]+ (2 cyc)"| DMEM
    CORE <--> BUS
    BUS <--> TM
    BUS <--> SH
    BUS <--> BA
    BUS <--> PM
    TM -->|"shift / load / store strobes"| SH
    SH <-->|"single-tap inline bit stream"| BA
    TM --> PM
    SH --> PM
    BA --> PM
    PM -->|"pin_sync & edge pulses"| TM
    PM -->|"pin_sync"| SH
    PM -->|"pin_sync & edge pulses"| BA
```

---

## 2. Block-by-Block Plain-English Guide

Every hardware block lives in its own single, readable SystemVerilog file under `src/`:

| Block | File | Lines | What It Does (Plain English) | Why We Built It This Way |
|---|---|---:|---|---|
| **Top-Level Wiring** | `src/tt_um_segfault610_flexpsm.sv` | 457 | Connects all blocks, the 256-port I/O mux, system scratch/GPIO/timer regs, and chip pads | Keeps every module decoupled and independently testable |
| **PSM-16 Control Core** | `src/flex_psm16.sv` | 529 | Tiny 8-bit processor: 8 registers, 10-bit PC, 8-deep call stack, folded ALU, `WAIT`/`WAIT_T` | Strictly 2 cycles/instruction (no pipeline hazards!) enables compile-time WCET proofs (`@budget`) and registered `ir_reg` pre-fetch hides the 7.5 ns SRAM read delay |
| **Dual-Mode Timers (×4)** | `src/flex_timer.sv` | 463 | Generates exact baud clocks (`60 Hz`–`15 MHz`), `EXT_CLK` slave clocking, `PWM` pulses (WS2812), `DEADLINE_16`, `CHAIN` (`CS_n`), I²C stretch, and 1-rule edge-blanked clock recovery | One compact timer design replaces separate UART/SPI/I²C/PWM/watchdog timers |
| **Polymorphic Shifters (×4)** | `src/flex_shifter.sv` | 363 | Shifts 8- or 16-bit data in/out with auto Start/Stop/ACK bits; morphs into continuous 16-bit `MATCH_CONT` pattern matcher or 4-input `LUT4` combinational gate | Reuses the exact same 16 flip-flops for TX, RX, SFD sync detection, or custom glue logic |
| **Shared Bit-Assist** | `src/flex_bitassist.sv` | 491 | Parameterized 1–32-bit CRC engine (4 bits/cycle = 1 byte every 2 cycles), CAN/USB bit-stuffing, NRZI, 10BASE-T Manchester, and USB differential SE0 | High-speed bit-level math that would be too slow in software, parameterized so new protocols need zero new hardware |
| **DMEM Ring Queues** | `src/flex_dmem_queues.sv` | 236 | Slices 1 single-port 2 KB SRAM into 8 configurable FIFO rings (`Q0..Q7`, 16B–2048B) with overflow/underflow guards | Because PSM-16 accesses DMEM at most once every 2 cycles, Host SPI gets a guaranteed slot within ≤ 1 cycle without ever stalling protocol timing |
| **Output-Centric Pin Matrix** | `src/flex_pinmux.sv` | 217 | Each output pin picks 1 owner (`GPIO`, `SH0..3`, `TM0..3`, `ASSIST_P/N`, `LUT0..3`, `HIZ`) + open-drain & invert; 2-FF input synchronizers + edge detectors | Eliminates bidirectional crossbar conflicts and makes open-drain safety mathematically provable by construction |
| **Host SPI Target** | `src/flex_host_spi.sv` | 390 | Mode 0 SPI slave (up to 15 MHz) for loading programs, pushing/popping queues live, peeking/poking registers, and receiving `host_irq` | Standard 4-wire interface usable by any MCU, Raspberry Pi, or SoC-FPGA HPS |
| **SRAM Wrapper** | `src/flex_sram.sv` | 128 | Selects generic behavioral SRAM (fast RTL sim / FPGA M10K) or foundry `RM_IHPSG13_1P_1024x16_c2_bm_bist` (ASIC layout & `MACROS=1` sim) | Lets the exact same RTL run on Icarus, Verilator, Chameleon96 Cyclone V, and IHP 130nm silicon |

---

## 3. Five Key Design Ideas

1. **Registered `ir_reg` Pre-Fetch + Strictly 2-Cycle Execution (`src/flex_psm16.sv`):**
   - In the worst-case Slow corner (`1.08 V, 125°C`), the foundry SRAM takes `7.5 ns` just to output a read word (`A_CLK -> A_DOUT`).
   - During `S_EXEC`, the core pre-computes `exec_next_pc` and starts reading the next instruction from `IMEM` immediately, latching it into a 16-bit flip-flop `ir_reg` on the edge entering `S_EXEC`. This cuts `> 7 ns` off the critical path while adding only 1 boot fill cycle at reset — every steady-state instruction (including single-port DMEM `LD`) still executes in **exactly 2 clock cycles (30 MIPS at 60 MHz)**.
2. **Compile-Time WCET Proofs + Runtime Sticky `MISSED` Flag:**
   - Because every instruction takes exactly 2 clock cycles, `tools/flexasm.py` (`flexcheck`) builds the control-flow graph and proves `@budget` timing limits *before* simulation.
   - At runtime, `WAIT_T` latches a sticky `MISSED` (`M`) flag if a loop ever arrives late to a timer deadline — timing bugs cannot hide silently.
3. **One-Rule Edge-Blanked Clock Recovery (`src/flex_timer.sv`):**
   - When `RESYNC_EN=1`, the first edge on the RX pin after a sample tick snaps the timer to the half-bit center (`baud_cnt <= div12, out_state <= 0`) and sets `resync_armed <= 0` until the next sample tick.
   - That single 1-bit rule tracks asynchronous clocks for UART, CAN, USB NRZI, and ignores mid-bit Manchester trap edges automatically.
4. **Polymorphic Shifters (`TX / RX / MATCH_CONT / LUT4`):**
   - A 16-bit shifter already owns 16 buffer flip-flops. Setting `LUT4_EN=1` turns those 16 bits into a 4-input combinational lookup table over any 4 synchronized input pins, enabling zero-CPU hardware parity, chip-select decoding, or glue logic after tapeout.
5. **Output-Centric Pin Ownership Matrix (`src/flex_pinmux.sv`):**
   - Instead of peripherals fighting over pins, each output pad selects one owner. When `OD_EN=1`, `uio_out` is hardwired to `0` and `uio_oe` drives low only when `val==0` — formally proven to never drive a strong `1` on an open-drain bus.

---

## 4. Honest Architectural Comparison & Tradeoffs

| Approach | Flexibility Post-Tapeout | High-Speed Timing (10M Eth / USB) | Simplicity to Learn & Verify | Silicon & SRAM Cost |
|---|---|---|---|---|
| **Fixed Peripheral Chip** (hardcoded UART/SPI/I²C) | Poor (cannot add new protocols) | High (for fixed ones only) | Medium | Low |
| **Generic Single CPU** (bit-banging GPIOs) | High | Poor (jitter, slow CRC/Manchester) | Medium | Medium |
| **Multi-Core Timed Bit-Bangers** (e.g., 8 parallel tiny CPUs) | High (4+ concurrent protocols) | High | Complex (8 CPUs, multi-core memory arbiter) | High (many SRAMs or large regfiles) |
| **FlexPSM (Two-Plane Split)** | **High** (12+ diverse protocols + `LUT4`) | **High** (60 MHz autonomous WireFabric) | **Simple** (1 sequential 2-cycle core, 0 hazards) | **Low** (**only 2 SRAMs**, 39.6% util) |

### Honest Weaknesses & Tradeoffs
- **Concurrency:** With 1 control core, 4 timers, and 4 shifters, FlexPSM runs **1 complex protocol** (Ethernet/USB) or **2 simpler protocols simultaneously** (such as our live UART↔SPI bridge), rather than 4+ independent protocols at once.
- **Bit-Assist Sharing:** There is 1 shared Bit-Assist unit (CRC + bit-stuffer + NRZI/Manchester), so two protocols cannot use hardware CRC simultaneously without saving/restoring CRC state.
- **Host SPI `POP_QUEUE` Turnaround:** At maximum 15 MHz Host SPI (`clk/4`), back-to-back `POP_QUEUE` bytes need at least 4 system cycles (67 ns) of inter-byte turnaround for the 2-FF SCK synchronizer + single-port DMEM SRAM read.
- **External Physical Layer:** Differential/high-voltage buses (I²C pull-ups, CAN transceiver, USB series resistors + D- pull-up, Ethernet transformer) require standard passive/PHY components off-chip.
