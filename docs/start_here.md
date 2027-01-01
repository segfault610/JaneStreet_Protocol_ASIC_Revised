# Start Here — A Plain-English Guide to FlexPSM

New to computer architecture, hardware protocols, or SoC-FPGAs? Read this page first. Everything is explained in plain words without unnecessary jargon.

---

## 1. What Problem Does This Chip Solve?

Electronic chips talk to each other over copper wires by toggling voltages HIGH (`1`) and LOW (`0`) at exact times. Each "language" of wire rules is called a **protocol** — for example:
- **UART** (serial console on microcontrollers)
- **SPI** (talking to flash memory, displays, sensors)
- **I²C** (2-wire shared bus with pull-up resistors and clock stretching)
- **CAN** (cars and robotics)
- **USB Low-Speed** (keyboards and mice)
- **10BASE-T Ethernet** (10 Mbit/s network packets)
- **WS2812** (single-wire addressable RGB LEDs)

Normally, you have two bad choices when building a silicon chip (ASIC):
1. **Hardcode fixed circuits** (one UART circuit, one SPI circuit, one I²C circuit). Once the chip is manufactured, you can **never** add a new protocol.
2. **Use a regular CPU to toggle pins in software ("bit-banging").** A normal CPU is too slow and unpredictable for 10 Mbit/s Ethernet or USB bit-stuffing — one extra branch or memory stall makes a bit arrive late.

**FlexPSM sits in the sweet spot in between.** None of UART, SPI, I²C, CAN, USB, Ethernet, or WS2812 is hardcoded into the silicon. Instead, FlexPSM splits the work cleanly into **two simple layers**:

1. **Plane 1 — The Brain (`PSM-16`):** One very small, easy-to-understand 8-bit processor (8 registers, 1024-instruction program memory). Every normal instruction takes **exactly 2 clock cycles** — no hidden pipeline stalls, no caches, no surprises. It decides *what* packet/byte to send next.
2. **Plane 2 — The Hands (`WireFabric`):** Four programmable timers, four 16-bit shift registers, one shared CRC/line-coding helper (`Bit-Assist`), and a Pin Matrix. Once the Brain configures them, the Hands toggle the actual wires at the full **60 MHz** chip clock with **zero jitter**, while the Brain sleeps cleanly waiting for the next byte event.

> **Analogy:** Think of a conductor (`PSM-16`) and a small orchestra (`WireFabric`). The conductor doesn't pluck every single guitar string at 10 million times per second — the conductor hands each musician their tempo (`Timer`) and sheet music (`Shifter`), and only waves a baton at the end of each measure (`WAIT` / byte boundary).

---

## 2. Plain-English Glossary (For Beginners)

| Term | Plain-English Meaning |
|---|---|
| **Clock (`60 MHz`)** | A heartbeat pulsing 60 million times per second (once every `16.67 ns`). Every flip-flop updates on the rising edge of this heartbeat. |
| **Flip-Flop / Register** | A 1-bit (or 8-bit) memory box that holds its value between clock ticks. |
| **SRAM Macro** | A dense block of memory supplied by the chip factory. FlexPSM uses **only 2 identical SRAM blocks**: 2 KB for programs (`IMEM`) and 2 KB for data queues (`DMEM`). |
| **Shift Register (`Shifter`)** | A conveyor belt for bits. You drop an 8-bit or 16-bit byte in all at once; on every timer tick it pushes 1 bit out onto a wire (TX) or pulls 1 bit in from a wire (RX). |
| **LUT4 Mode** | A clever trick: a 16-bit shift register holds 16 bits, which is also the exact size of a **4-input truth table** ($2^4 = 16$). So any unused shifter can act as a tiny programmable hardware logic gate (like a 4-bit parity or address decoder) with zero CPU cycles! |
| **Open-Drain (`OD`)** | A safety mode required by I²C: the pin can ONLY pull the wire to `0` (LOW) or let go (`Hi-Z`, letting an external resistor pull it to `1`). Two chips on the same wire can never short-circuit each other. |
| **Clock Stretching** | In I²C, a slow sensor can hold the clock wire LOW to say *"hold on, I'm not ready yet!"* FlexPSM's timer watches the physical wire and automatically pauses until the sensor lets go. |
| **CRC (Cyclic Redundancy Check)** | A math checksum appended to packets (Ethernet CRC-32, USB CRC-16, CAN CRC-15) to detect corrupted bits. FlexPSM computes any polynomial up to 32 bits in hardware at 4 bits/cycle (1 byte every 2 clock cycles). |
| **Bit-Stuffing** | Inserting an extra opposite bit after 5 or 6 identical bits in a row (used by CAN and USB) so the receiver never loses track of the sender's clock. |
| **One-Rule Clock Recovery** | When receiving data with no clock wire, the timer restarts its phase on a pin edge — **but only once per bit tick**. That single rule works for UART, CAN, USB, and even Manchester (ignoring the extra mid-bit edge). |
| **WCET (`@budget`)** | **Worst-Case Execution Time.** Because every PSM-16 instruction takes exactly 2 clock cycles, our assembler mathematically proves *before running* that your protocol loop will never be too slow for its bit rate. |
| **SoC-FPGA (Chameleon96)** | A chip combining a real Linux ARM computer (**HPS**) and a reconfigurable hardware fabric (**FPGA**) on the same silicon. We load our ASIC RTL into the FPGA fabric (`.rbf` file), and a plain C program running on Linux talks to it by reading/writing memory addresses (`0xFF230000`) via `/dev/mem` — just like talking to a real peripheral! |
| **GDS / DRC / LVS** | **GDS** is the final geometric blueprint sent to the chip factory. **DRC** checks physical manufacturing rules (wire widths/spacings). **LVS** proves the physical layout matches the Verilog circuit netlist 1-for-1. |

---

## 3. How to Explain & Defend FlexPSM to Judges

If someone asks *"Why did you design FlexPSM this way instead of a regular CPU, fixed peripherals, or an 8-core bit-banger?"*, here is the honest, crisp answer:

1. **Why not fixed UART/SPI/I²C blocks?**
   - Fixed blocks fail the core goal of the competition: after tapeout, you cannot add WS2812, a custom 16-bit scrambled protocol, or a new framed bus. Every protocol in FlexPSM is a small `.fpsm` text file loaded into SRAM after power-up.
2. **Why a Two-Plane Split (`1 Control Core + Autonomous WireFabric`) instead of 8 tiny parallel CPUs?**
   - **Simplicity & inspectability:** One single sequential program is far easier to write, debug, and verify than 8 parallel processors racing over a shared-memory arbiter.
   - **Physical efficiency:** FlexPSM needs **only 2 foundry SRAM macros** (1 IMEM + 1 DMEM), fitting comfortably in **39.6% of the 8×4 die** at **64.9 MHz worst-case slow corner / 104.0 MHz typical** and **~10 mW** power.
   - **No bit-banging bottlenecks:** Fast wire-level work (10 Mbit/s Manchester, 15 MHz SPI, 32-bit CRC, 16-bit pattern matching, `LUT4` combinational glue logic) runs in dedicated protocol-agnostic hardware primitives rather than burning CPU cycles per bit.
   - **Two layers of timing safety:** Compile-time static WCET proofs (`flexcheck @budget`) catch slow loops *before* you even simulate, and runtime `WAIT_T` latches a sticky hardware `MISSED` (`M`) flag if a deadline is ever missed at runtime.
3. **Honest Tradeoffs & Weaknesses (Never Hide These!):**
   - **Concurrency limit:** Because there is 1 control core and 4 shifters/4 timers, FlexPSM comfortably runs **1 complex protocol** (e.g., Ethernet or USB) or **2 simpler protocols simultaneously** (e.g., our concurrent UART↔SPI bridge). A multi-core design with 8 independent cores can run 4 independent protocols simultaneously, at the cost of 4×–8× more program memory and much higher multi-core complexity.
   - **Single-port SRAM turnaround:** Host SPI `POP_QUEUE` reads 2 KB single-port DMEM SRAM; at maximum 15 MHz Host SPI (`clk/4`), consecutive pop bytes need a 4-cycle inter-byte turnaround gap (automatically met by real microcontrollers/HPS bridges, explicitly documented for raw bit-banged hosts).
   - **No physical analog PHY on-die:** Like all digital Tiny Tapeout entries, high-speed/differential buses (USB, CAN, 10BASE-T Ethernet) need simple external passive resistors or a standard transceiver/transformer off-chip.

---

## 4. Recommended Reading Order

1. **This page** (`docs/start_here.md`) — big picture & plain-English terms.
2. [Architecture Specification](architecture.md) — each hardware block, why it exists, and exact tradeoffs.
3. [ISA & Register Map](isa.md) — the 16-bit instruction set and 256-port register map.
4. [Verification Plan & Results](vplan.md) — all 7 verification layers, 14 full-chip tests, real bugs caught, and honest coverage/limitations.
5. [Chameleon96 FPGA Testing Guide](fpga_guide.md) — how to load `.rbf` images and run standalone C tests directly on the board.
