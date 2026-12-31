# FlexPSM Hardware Architecture (Refined Approach E)

FlexPSM refines the original Approach E specification to eliminate complex bidirectional crossbars ("jumping arrows") in favor of a **strictly layered, output-centric, single-bus microarchitecture** that is smaller, faster at 60 MHz, and formally provable.

## Clean Layered Block Diagram

```mermaid
flowchart TB
    subgraph HOST["Host & Foundry SRAM Layer (2x RM_IHPSG13_1P_1024x16)"]
        SPI["Host SPI Target\nMode 0 up to 15 MHz\nui[2:0], uo[1:0]"]
        IMEM["IMEM SRAM (Macro 1)\n1024 x 16-bit\nProgram + init_fabric"]
        DMEM["DMEM Queue Engine (Macro 2)\n2048 x 8-bit · Q0..Q7 Rings\nZero-Stall PSM/Host Arbiter"]
    end

    subgraph CTRL["Plane 1: PSM-16 Control Core (60 MHz, Strictly 2 Cycles/Instr)"]
        CORE["PSM-16 Core\n8x8b RF · Folded 3-Group ALU\n10b PC · 8-Deep Call Stack\nZero-Jitter WAIT / WAIT_T (M flag)"]
    end

    BUS["Unified 256-Port 8-bit Synchronous I/O Bus (0x00..0xFF)"]

    subgraph DATA["Plane 2: Autonomous 60 MHz WireFabric + Bit-Assist Datapath"]
        TM["4x Fractional Timers (TM0..TM3)\n12b Int + 8b Frac + Prescaler\nEXT_CLK / PWM / DEADLINE / Stretch / Chain"]
        SH["4x Polymorphic 16b Shifters (SH0..SH3)\nDouble-Buf TX/RX · Start/Stop/ACK\nMATCH_CONT · LUT4 Glue Logic"]
        BA["Shared Bit-Assist Unit\n1..32b CRC · CAN/USB Bit-Stuff\nNRZI & 10BASE-T Manchester · SE0"]
    end

    PM["Output-Centric Pin Matrix & 2-FF Input Synchronizers\n19 Protocol Pins: uio[7:0] (Bidir/OD), ui[7:3] (In), uo[7:2] (Out)\nMutual Exclusion & Open-Drain Guaranteed by Construction"]

    SPI -->|"Load/Read (halted)"| IMEM
    SPI <-->|"Live Push/Pop/Raw"| DMEM
    SPI -->|"Run/Halt/Reset/IRQ"| CORE
    IMEM -->|"instr[15:0]"| CORE
    CORE <-->|"LD/ST Q[0..7]+ (2 cyc!)"| DMEM
    CORE <--> BUS
    BUS <--> TM
    BUS <--> SH
    BUS <--> BA
    BUS <--> PM
    TM -->|"shift/load/store strobes"| SH
    SH <-->|"single-tap inline stream"| BA
    TM --> PM
    SH --> PM
    BA --> PM
    PM -->|"pin_sync / edges"| TM
    PM -->|"pin_sync"| SH
    PM -->|"pin_sync / edges"| BA
```

## Key Architectural Refinements Over Initial Draft

1. **Output-Centric Pin Ownership Matrix (`src/flex_pinmux.sv`):**
   - Instead of every shifter/timer fighting over a bidirectional pin crossbar, each of the 14 output-capable pads (`P0..P7`, `P13..P18`) owns a single 4-bit `OUT_SEL` register (`GPIO`, `SH0..3`, `TM0..3`, `ASSIST_P/N`, `LUT0..3`, `HIZ`) plus `OD_EN` and `OUT_INV`.
   - Mutual exclusion and open-drain electrical safety (`OD_EN=1` → `uio_out=0`, `uio_oe=oe & ~val`) are guaranteed by construction and formally proven by unbounded k-induction (`tb/formal/formal_pinmux.sby`).

2. **Registered `ir_reg` Pre-Fetch + Strictly 2-Cycle Execution Including Single-Port DMEM `LD` (`src/flex_psm16.sv`):**
   - `IMEM` (`RM_IHPSG13_1P_1024x16_c2_bm_bist`) has `7.5 ns` `A_CLK -> A_DOUT` latency in the Slow `1.08V 125°C` corner. During `S_EXEC`, the core pre-computes `exec_next_pc` and pre-fetches the next instruction from `IMEM` so `imem_rdata` drives **only** the 16-bit registered instruction register `ir_reg[15:0]` (cutting `+7.1 ns` off the execute/ALU/I/O critical path while adding only 1 boot fill cycle at reset).
   - Because `DMEM` also has 1-cycle registered read latency, `LD rX, Q[q]+` issues the DMEM read in `S_EXEC` and overlaps capturing `q_rdata -> regs[ld_dst]` in `S_LD_WB` with latching the pre-fetched `ir_reg <= imem_rdata` simultaneously.
   - Result: **Every steady-state non-WAIT instruction — including `LD` and `ST` — executes in exactly 2 clock cycles (30 MIPS at 60 MHz)** with zero forwarding muxes, zero hazards, and zero wakeup jitter.
   - Because PSM accesses DMEM at most once every 2 cycles (`S_EXEC`), Host SPI is guaranteed a zero-contention DMEM slot within ≤ 1 cycle without ever stalling the PSM.

3. **Wide-Range 12-Bit + 8-Bit Fractional + Prescaled Baud Dividers (`src/flex_timer.sv`):**
   - Extends the 8-bit divider to 12-bit integer (`CMP_LO` + `CMP_EXT[3:0]`), 8-bit fractional accumulator (`FRAC`), and 3-bit power-of-2 prescaler (`/1../128`), covering **60 Hz through 15 MHz** at 60 MHz system clock with < 0.05% error (115.2 kbaud, 9600 baud, 400 kHz I²C, 1.5 Mbit/s USB, 5–15 MHz SPI, 10 Mbit/s Ethernet).

4. **Single-Tap Inline Bit-Assist + 4-Bit/Cycle CRC (`src/flex_bitassist.sv`):**
   - Processes 1 byte of arbitrary-polynomial CRC (up to 32-bit) in 2 clock cycles — matching the exact 2-cycle PSM-16 instruction pitch so `@crc_feed rX` requires zero wait states while halving combinational area and critical-path depth.

5. **Zero-Lag 15 MHz Host SPI Target (`src/flex_host_spi.sv`):**
   - Shifts `MISO` on the synchronized rising edge (`sck_rise`, 2 cycles after the host sampled) with a `tx_load_pend` lookahead mux, providing full setup/hold margin from DC all the way to **15 MHz (`clk / 4`)** — verified in simulation and on the Chameleon96 Cyclone V FPGA.
