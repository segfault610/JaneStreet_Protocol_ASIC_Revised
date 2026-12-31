# FlexPSM ISA, 256-Port I/O Map & Host SPI Reference

## 1. PSM-16 16-Bit Instruction Set

Every instruction is strictly 1 word (16 bits) in 1024×16 IMEM and executes in **exactly 2 clock cycles** (except `WAIT`/`WAIT_T` while sleeping).

| Format | Bit Encoding `[15:0]` | Mnemonics & Semantics |
|---|---|---|
| `ALU_IMM` | `0_oooo \| rrr \| iiiiiiii` | `LOAD(0)`, `AND(1)`, `OR(2)`, `XOR(3)`, `TEST(4)`, `ADD(5)`, `ADDC(6)`, `SUB(7)`, `SUBC(8)`, `CMP(9)` with `imm8` |
| `IO_IMM` | `0_101d \| rrr \| pppppppp` | `IN rX, port8` (`d=0`) / `OUT rX, port8` (`d=1`) across `0x00..0xFF` |
| `DMEM_OP` | `0_110d \| rrr \| 0000_a_qqq` | `LD rX, Q[q][+]` (`d=0`) / `ST rX, Q[q][+]` (`d=1`); `a=1` auto-increments ring ptr |
| `WAIT` | `0_1110 \| bbb \| mmmmmmmm` | Zero-jitter sleep until event bank `bbb` matches `mask8` |
| `WAIT_T` | `0_1111 \| a_tt \| mmmmmmmm` | Deadline wait on `TM[tt]` (or early `ev_bank0 & mask8`); sets sticky `M` if already expired; `a=1` auto-clears `TM_FLAG` |
| `ALU_REG` | `100_00 \| xxx \| yyy \| 0_oooo` | `rX <- rX OP rY` (`LOAD..CMP`) |
| `IO_IND` | `100_01 \| xxx \| yyy \| 0000d` | Indirect `IN rX, (rY)` (`d=0`) / `OUT rX, (rY)` (`d=1`) |
| `SHIFT` | `100_10 \| xxx \| 000 \| sssss` | `SL0(0)`, `SL1(1)`, `SLX(2)`, `SLA(3)`, `RL(4)`, `SR0(5)`, `SR1(6)`, `SRX(7)`, `SRA(8)`, `RR(9)`, `SWAP(10)`, `BITREV(11)`, `NOT(12)`, `INC(13)`, `DEC(14)` |
| `JUMP` | `101 \| ccc \| aaaaaaaaaa` | Jump to 10-bit `addr` if condition `ccc` (`ALWAYS, Z, NZ, C, NC, E, NE, M`) |
| `CALL` | `110 \| ccc \| aaaaaaaaaa` | Push `PC+1` onto 8-deep hardware call stack and jump if `ccc` |
| `RET/SYS` | `111 \| ccc \| 000000_ssss` | `RET cond(0)`, `NOP(1)`, `CLR_M(2)`, `SET_IRQ(3)`, `HALT(4)`, `SET_E(5)`, `CLR_E(6)`, `CLR_C(7)`, `SET_C(8)` |

### Event Banks for `WAIT bank, mask8`
- **Bank 0:** `{TM3_FLAG, TM2_FLAG, TM1_FLAG, TM0_FLAG, SH3_FLAG, SH2_FLAG, SH1_FLAG, SH0_FLAG}`
- **Bank 1:** `{Q3_NE, Q2_NE, Q1_NE, Q0_NE, PIN_EV3, PIN_EV2, PIN_EV1, PIN_EV0}`
- **Bank 2:** `{Q0_NE, ASSIST_EV, TM1_FLAG, TM0_FLAG, SH3_FLAG, SH2_FLAG, SH1_FLAG, SH0_FLAG}`
- **Bank 3:** Wait until `(Bank 0 & mask8) == 0`
- **Bank 4:** `{Q7_NE, Q6_NE, Q5_NE, Q4_NE, Q3_FULL, Q2_FULL, Q1_FULL, Q0_FULL}`
- **Bank 5 / 6 / 7:** Direct synchronized pin levels (`P0..P7` high / `P0..P7` low / `P8..P12` high)

---

## 2. 256-Port I/O Map (`0x00..0xFF`)

| Range | Block | Registers |
|---|---|---|
| `0x00..0x1F` | **SYS & GPIO** | `0x00..0x02` `EV_BANK0..2`, `0x03` `SYS_FLAGS`, `0x04..0x06` 24-bit global timer `G0..G2`, `0x08..0x0F` `GPIO_IN/OUT/OE/SET/CLR`, `0x10..0x17` `SCRATCH0..7`, `0x18` `IRQ_CFG` |
| `0x20..0x5F` | **SH0..SH3** (16B each) | `+0` `CTL`, `+1` `CFG`, `+2/+3` `DATA_LO/HI`, `+4/+5` `DATA_REV_LO/HI`, `+6/+7` `MATCH_LO/HI` (or LUT4 inputs), `+8/+9` `MASK_LO/HI`, `+A` `STATUS` |
| `0x60..0x9F` | **TM0..TM3** (16B each) | `+0` `CTL`, `+1` `CFG`, `+2` `CMP_LO`, `+3` `CMP_HI`, `+4` `FRAC`, `+5` `CMP_EXT` (`DIV_HI`/`PRESC`/`HALF`), `+6` `STATUS`, `+7` `CMD`, `+8` `TRIG`, `+9/+A` `COUNT_LO/HI` |
| `0xA0..0xBF` | **BITASSIST** | `0xA0` `ROUTE`, `0xA1` `STUFF`, `0xA2` `CRC_CFG`, `0xA3` `CRC_CTL`, `0xA4..0xA7` `CRC_POLY0..3`, `0xA8..0xAB` `CRC_VAL0..3`, `0xAC` `CRC_FEED_BYTE`, `0xAD` `CRC_FEED_BIT`, `0xAE` `RX_PIN`, `0xAF` `STATUS`, `0xB0` `MANCH_DIV` |
| `0xC0..0xDF` | **DMEM Queues** (`Q0..Q7`, 4B each) | `+0` `Q_DATA`, `+1` `Q_COUNT` (W: reset ptrs), `+2` `Q_CFG` (`[7:3]` base*64B, `[2:0]` size 16B..2048B), `+3` `Q_STATUS` |
| `0xE0..0xFF` | **PINMUX** | `0xE0..0xE7` `P0..P7` cfg, `0xE8..0xED` `P13..P18` cfg, `0xF0..0xF3` `PIN_EV0..3_CFG`, `0xF4` `PIN_EV_STATUS` (W1C) |

---

## 3. Host SPI Target Protocol (Mode 0, up to 15 MHz)

| Opcode | Command | Wire Format |
|---|---|---|
| `0x00` | `GET_ID` | TX: `00 00 00 00 00` → RX: `xx 'F' 'P' 'S' 'M'` |
| `0x01` | `GET_STATUS` | TX: `01 + 5 dummy` → RX: `xx status pc_lo pc_hi q0_cnt q1_cnt` |
| `0x02` | `SET_CTRL` | TX: `02 ctrl` (`bit0=run`, `bit1=soft_rst`, `bit2=irq_clr`) |
| `0x10` | `WRITE_IMEM` | TX: `10 addr_lo addr_hi (word_lo word_hi)*` (when halted) |
| `0x11` | `READ_IMEM` | TX: `11 addr_lo addr_hi 00 (00 00)*` → RX: 4B hdr + `(word_lo word_hi)*` |
| `0x20\|q` | `PUSH_QUEUE(q)` | TX: `(20\|q) data*` (live while running!) |
| `0x30\|q` | `POP_QUEUE(q)` | TX: `(30\|q) 00 (00)*` → RX: 2B hdr + `data*` (live while running!) |
| `0x40` | `GET_QCOUNTS` | TX: `40 + 8 dummy` → RX: `xx q0..q7` |
| `0x50` | `WRITE_DMEM_RAW` | TX: `50 addr_lo addr_hi data*` |
| `0x51` | `READ_DMEM_RAW` | TX: `51 addr_lo addr_hi 00 (00)*` → RX: 4B hdr + `data*` |
| `0x60` | `WRITE_IO` | TX: `60 port8 val8` (when halted) |
| `0x61` | `READ_IO` | TX: `61 port8 00 00` → RX: `xx xx xx val8` (when halted) |
