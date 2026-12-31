; ============================================================================
; FlexPSM Standard Driver Macro Library (lib/wirefab.inc)
; Zero-overhead macros expanding cleanly into 1-4 PSM-16 instructions.
; ============================================================================

; --- Named Queue Constants ---
.const Q_HOST_TX 0
.const Q_HOST_RX 1
.const Q_BUF2    2
.const Q_BUF3    3
.const Q_BUF4    4
.const Q_BUF5    5
.const Q_BUF6    6
.const Q_BUF7    7

; --- System & GPIO Ports ---
.const PORT_EV_BANK0    0x00
.const PORT_EV_BANK1    0x01
.const PORT_EV_BANK2    0x02
.const PORT_SYS_FLAGS   0x03
.const PORT_TIMER_G0    0x04
.const PORT_TIMER_G1    0x05
.const PORT_TIMER_G2    0x06
.const PORT_GPIO_IN_LO  0x08
.const PORT_GPIO_IN_HI  0x09
.const PORT_GPIO_OUT_LO 0x0A
.const PORT_GPIO_OUT_HI 0x0B
.const PORT_GPIO_OE_LO  0x0C
.const PORT_GPIO_OE_HI  0x0D
.const PORT_GPIO_SET_LO 0x0E
.const PORT_GPIO_CLR_LO 0x0F
.const PORT_SCRATCH0    0x10
.const PORT_SCRATCH1    0x11
.const PORT_SCRATCH2    0x12
.const PORT_SCRATCH3    0x13
.const PORT_SCRATCH4    0x14
.const PORT_SCRATCH5    0x15
.const PORT_SCRATCH6    0x16
.const PORT_SCRATCH7    0x17
.const PORT_IRQ_CFG     0x18

; --- Shifter Register Offsets (base = 0x20 + 16*n) ---
.const SH0_BASE 0x20
.const SH1_BASE 0x30
.const SH2_BASE 0x40
.const SH3_BASE 0x50
.const SH_OFF_CTL      0x00
.const SH_OFF_CFG      0x01
.const SH_OFF_DATA_LO  0x02
.const SH_OFF_DATA_HI  0x03
.const SH_OFF_REV_LO   0x04
.const SH_OFF_REV_HI   0x05
.const SH_OFF_MATCH_LO 0x06
.const SH_OFF_MATCH_HI 0x07
.const SH_OFF_MASK_LO  0x08
.const SH_OFF_MASK_HI  0x09
.const SH_OFF_STATUS   0x0A

; --- Timer Register Offsets (base = 0x60 + 16*n) ---
.const TM0_BASE 0x60
.const TM1_BASE 0x70
.const TM2_BASE 0x80
.const TM3_BASE 0x90
.const TM_OFF_CTL      0x00
.const TM_OFF_CFG      0x01
.const TM_OFF_CMP_LO   0x02
.const TM_OFF_CMP_HI   0x03
.const TM_OFF_FRAC     0x04
.const TM_OFF_CMP_EXT  0x05
.const TM_OFF_STATUS   0x06
.const TM_OFF_CMD      0x07
.const TM_OFF_TRIG     0x08
.const TM_OFF_COUNT_LO 0x09
.const TM_OFF_COUNT_HI 0x0A

; --- Bit-Assist Ports ---
.const PORT_BA_ROUTE     0xA0
.const PORT_BA_STUFF     0xA1
.const PORT_BA_CRC_CFG   0xA2
.const PORT_BA_CRC_CTL   0xA3
.const PORT_BA_CRC_POLY0 0xA4
.const PORT_BA_CRC_POLY1 0xA5
.const PORT_BA_CRC_POLY2 0xA6
.const PORT_BA_CRC_POLY3 0xA7
.const PORT_BA_CRC_VAL0  0xA8
.const PORT_BA_CRC_VAL1  0xA9
.const PORT_BA_CRC_VAL2  0xAA
.const PORT_BA_CRC_VAL3  0xAB
.const PORT_BA_CRC_FEEDB 0xAC
.const PORT_BA_CRC_FEEDI 0xAD
.const PORT_BA_RX_PIN    0xAE
.const PORT_BA_STATUS    0xAF
.const PORT_BA_MANCH_DIV 0xB0

; --- Pinmux & Edge Event Ports ---
.const PORT_PIN_CFG_BASE 0xE0
.const PORT_PIN_EV0_CFG  0xF0
.const PORT_PIN_EV1_CFG  0xF1
.const PORT_PIN_EV2_CFG  0xF2
.const PORT_PIN_EV3_CFG  0xF3
.const PORT_PIN_EV_STAT  0xF4

; ============================================================================
; Standard Driver Macros
; ============================================================================

; Wait for shifter RX data and read byte into reg
.macro @rx_wait sh, reg
    WAIT 0, (1 << sh)
    IN reg, (0x20 + (sh << 4) + 0x02)
.endmacro

; Wait for shifter RX 16-bit word (hi, lo)
.macro @rx_wait16 sh, reg_hi, reg_lo
    WAIT 0, (1 << sh)
    IN reg_hi, (0x20 + (sh << 4) + 0x03)
    IN reg_lo, (0x20 + (sh << 4) + 0x02)
.endmacro

; Wait for shifter TX buffer ready and write byte from reg
.macro @tx_wait sh, reg
    WAIT 0, (1 << sh)
    OUT reg, (0x20 + (sh << 4) + 0x02)
.endmacro

; Wait for shifter TX buffer ready and write 16-bit word (hi, lo)
.macro @tx_wait16 sh, reg_hi, reg_lo
    WAIT 0, (1 << sh)
    OUT reg_hi, (0x20 + (sh << 4) + 0x03)
    OUT reg_lo, (0x20 + (sh << 4) + 0x02)
.endmacro

; Wait for shifter MATCH_CONT hit and clear flag
.macro @match_wait sh, tmp
    WAIT 0, (1 << sh)
    LOAD tmp, 0x21
    OUT tmp, (0x20 + (sh << 4) + 0x0A)
.endmacro

; Wait for timer tick/done and clear flag
.macro @wait_tick tm
    WAIT_T tm, 1, 0x00
.endmacro

; Pull one byte from DMEM ring queue (waits if Q0..Q3 empty)
.macro @host_pull q, reg
    WAIT 1, (1 << (4 + q))
    LD reg, Q[q]+
.endmacro

; Push one byte into DMEM ring queue and pulse IRQ if desired
.macro @host_push q, reg
    ST reg, Q[q]+
.endmacro

; Feed byte into CRC engine
.macro @crc_feed reg
    OUT reg, 0xAC
.endmacro

; Reset CRC engine to all-1s (standard Ethernet/USB/CAN init)
.macro @crc_reset_ones tmp
    LOAD tmp, 0x02
    OUT tmp, 0xA3
.endmacro

; Reset CRC engine to 0
.macro @crc_reset_zero tmp
    LOAD tmp, 0x04
    OUT tmp, 0xA3
.endmacro
