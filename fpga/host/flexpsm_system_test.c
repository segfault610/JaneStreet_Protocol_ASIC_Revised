/*
 * Standalone On-Board C Final System Test: Complete FlexPSM ASIC (flexpsm_system.rbf)
 * Runs 100% locally on the Chameleon96 ARM HPS via /dev/mem (0xFF230000) — NO PC needed!
 *
 * Compile on Chameleon96: gcc -O2 -Wall -o flexpsm_system_test flexpsm_system_test.c
 * Run on Chameleon96:     ./flexpsm_system_test [rounds_per_protocol]
 */
#include <fcntl.h>
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/mman.h>
#include <time.h>
#include <unistd.h>

#include "flexpsm_programs.h"

#define BASE       0xFF230000u
#define HARNESS_ID 0x4650534Du /* "FPSM" */
#define CTRL_IDLE  0x1F01u
#define CTRL_TIE01 0x1F11u

static volatile uint32_t *reg;

static void spi_xfer(const uint8_t *tx, uint8_t *rx, size_t n) {
    uint32_t ctrl = reg[3];
    reg[3] = ctrl & ~1u;
    for (size_t i = 0; i < n; i++) {
        uint32_t r;
        reg[2] = tx[i];
        while ((r = reg[2]) & 256u) { }
        if (rx) rx[i] = (uint8_t)r;
    }
    reg[3] = ctrl | 1u;
}

static void fp_ctrl(uint8_t v) {
    uint8_t tx[2] = { 0x02, v };
    spi_xfer(tx, NULL, 2);
}

static void fp_load_imem(const uint16_t *words, size_t n) {
    uint8_t tx[260];
    fp_ctrl(0x06); /* soft_rst + halt + irq_clr */
    fp_ctrl(0x00);
    for (size_t off = 0; off < n; off += 128) {
        size_t chunk = (n - off > 128) ? 128 : (n - off);
        tx[0] = 0x10;
        tx[1] = (uint8_t)(off & 0xFFu);
        tx[2] = (uint8_t)((off >> 8) & 0x03u);
        for (size_t i = 0; i < chunk; i++) {
            tx[3 + 2 * i]     = (uint8_t)(words[off + i] & 0xFFu);
            tx[3 + 2 * i + 1] = (uint8_t)((words[off + i] >> 8) & 0xFFu);
        }
        spi_xfer(tx, NULL, 3 + 2 * chunk);
    }
}

static void fp_push_q(uint8_t q, const uint8_t *data, size_t n) {
    uint8_t tx[260];
    tx[0] = (uint8_t)(0x20u | (q & 7u));
    memcpy(tx + 1, data, n);
    spi_xfer(tx, NULL, 1 + n);
}

static void fp_pop_q(uint8_t q, uint8_t *out, size_t n) {
    uint8_t tx[260], rx[260];
    memset(tx, 0, 2 + n);
    tx[0] = (uint8_t)(0x30u | (q & 7u));
    spi_xfer(tx, rx, 2 + n);
    memcpy(out, rx + 2, n);
}

static uint8_t fp_qcount(uint8_t q) {
    uint8_t tx[9] = { 0x40 }, rx[9];
    spi_xfer(tx, rx, 9);
    return rx[1 + (q & 7u)];
}

static int wait_q(uint8_t q, uint8_t need) {
    for (int t = 0; t < 200000; t++) {
        if (fp_qcount(q) >= need) return 0;
    }
    return -1;
}

static uint32_t sw_crc32(const uint8_t *buf, size_t n) {
    uint32_t crc = 0xFFFFFFFFu;
    for (size_t i = 0; i < n; i++) {
        crc ^= buf[i];
        for (int b = 0; b < 8; b++)
            crc = (crc & 1u) ? ((crc >> 1) ^ 0xEDB88320u) : (crc >> 1);
    }
    return ~crc;
}

static uint16_t sw_usb_crc16(const uint8_t *buf, size_t n) {
    uint16_t crc = 0xFFFFu;
    for (size_t i = 0; i < n; i++) {
        crc ^= buf[i];
        for (int b = 0; b < 8; b++)
            crc = (crc & 1u) ? (uint16_t)((crc >> 1) ^ 0xA001u) : (uint16_t)(crc >> 1);
    }
    return (uint16_t)(~crc);
}

static uint8_t sw_crc8(const uint8_t *buf, size_t n) {
    uint8_t c = 0;
    for (size_t i = 0; i < n; i++) {
        c ^= buf[i];
        for (int b = 0; b < 8; b++)
            c = (c & 0x80u) ? (uint8_t)((c << 1) ^ 0x07u) : (uint8_t)(c << 1);
    }
    return c;
}

static uint16_t sw_can_crc15(const uint8_t *buf, size_t n) {
    uint16_t crc = 0;
    for (size_t i = 0; i < n; i++) {
        for (int b = 7; b >= 0; b--) {
            uint16_t fb = ((crc >> 14) & 1u) ^ ((buf[i] >> b) & 1u);
            crc = (uint16_t)(((crc << 1) & 0x7FFFu) ^ (fb ? 0x4599u : 0u));
        }
    }
    return crc;
}

static void fp_write_io(uint8_t port, uint8_t val) {
    uint8_t tx[3] = { 0x60, port, val };
    spi_xfer(tx, NULL, 3);
}

int main(int argc, char **argv) {
    int rounds = (argc > 1) ? atoi(argv[1]) : 200;
    int fd = open("/dev/mem", O_RDWR | O_SYNC);
    if (fd < 0) { perror("/dev/mem"); return 1; }
    reg = mmap(0, 4096, PROT_READ | PROT_WRITE, MAP_SHARED, fd, BASE);
    if (reg == MAP_FAILED) { perror("mmap"); return 1; }

    printf("==================================================================\n");
    printf(" FlexPSM Complete ASIC Standalone FPGA Verification (Chameleon96)\n");
    printf("==================================================================\n");

    uint32_t hid = reg[0];
    if (hid != HARNESS_ID) {
        fprintf(stderr, "FAIL: Harness ID=0x%08X (expected 0x%08X 'FPSM')\n", hid, HARNESS_ID);
        return 1;
    }

    uint32_t c0 = reg[1];
    usleep(500000);
    uint32_t c1 = reg[1];
    double mhz = (double)(c1 - c0) / 0.5 / 1e6;
    printf("Harness ID    : 0x%08X ('FPSM')\n", hid);
    printf("Fabric Clock  : %.2f MHz\n", mhz);

    /* Reset chip & verify 15 MHz Host SPI ID */
    reg[3] = CTRL_IDLE | 2u;
    reg[3] = CTRL_IDLE;
    uint8_t id_tx[5] = { 0x00, 0, 0, 0, 0 }, id_rx[5];
    spi_xfer(id_tx, id_rx, 5);
    if (memcmp(id_rx + 1, "FPSM", 4) != 0) {
        fprintf(stderr, "FAIL: Chip SPI ID mismatch!\n");
        return 1;
    }
    printf("Chip SPI ID   : %.4s (15 MHz Mode 0 Host SPI)\n", id_rx + 1);

    uint32_t rng = 0xCAFEBABEu;
    uint8_t tx[64], rx[64];

    /* 1. UART 3 Mbaud Loopback */
    reg[3] = CTRL_TIE01;
    fp_load_imem(prog_uart_3m, PROG_UART_3M_LEN);
    fp_ctrl(0x01);
    for (int r = 0; r < rounds; r++) {
        for (int i = 0; i < 64; i++) { rng = rng * 1664525u + 1013904223u; tx[i] = (uint8_t)(rng >> 24); }
        fp_push_q(0, tx, 64);
        if (wait_q(1, 64) != 0) { fprintf(stderr, "FAIL: UART timeout\n"); return 1; }
        fp_pop_q(1, rx, 64);
        if (memcmp(tx, rx, 64) != 0) { fprintf(stderr, "FAIL: UART mismatch round %d\n", r); return 1; }
    }
    printf("[PASS] UART 3 Mbaud      : %d rounds (%d bytes), 0 errors\n", rounds, rounds * 64);

    /* 2. SPI Master 5 MHz Loopback */
    reg[3] = CTRL_TIE01;
    fp_load_imem(prog_spi_5m, PROG_SPI_5M_LEN);
    fp_ctrl(0x01);
    for (int r = 0; r < rounds; r++) {
        for (int i = 0; i < 64; i++) { rng = rng * 1664525u + 1013904223u; tx[i] = (uint8_t)(rng >> 24); }
        fp_push_q(0, tx, 64);
        if (wait_q(1, 64) != 0) { fprintf(stderr, "FAIL: SPI timeout\n"); return 1; }
        fp_pop_q(1, rx, 64);
        if (memcmp(tx, rx, 64) != 0) { fprintf(stderr, "FAIL: SPI mismatch round %d\n", r); return 1; }
    }
    printf("[PASS] SPI Master 5 MHz  : %d rounds (%d bytes), 0 errors\n", rounds, rounds * 64);

    /* 3. 10BASE-T Ethernet 10 Mbit/s Manchester + CRC-32 */
    reg[3] = CTRL_IDLE;
    reg[6] = 0;
    fp_load_imem(prog_eth_10m, PROG_ETH_10M_LEN);
    fp_ctrl(0x01);
    for (int r = 0; r < rounds; r++) {
        tx[0] = 32;
        for (int i = 0; i < 32; i++) { rng = rng * 1664525u + 1013904223u; tx[1 + i] = (uint8_t)(rng >> 24); }
        fp_push_q(0, tx, 33);
        if (wait_q(1, 4) != 0) { fprintf(stderr, "FAIL: Eth timeout\n"); return 1; }
        fp_pop_q(1, rx, 4);
        uint32_t hw = (uint32_t)rx[0] | ((uint32_t)rx[1] << 8) | ((uint32_t)rx[2] << 16) | ((uint32_t)rx[3] << 24);
        uint32_t sw = sw_crc32(tx + 1, 32);
        if (hw != sw) { fprintf(stderr, "FAIL: Eth CRC32 hw=%08X sw=%08X\n", hw, sw); return 1; }
    }
    printf("[PASS] Eth 10BASE-T 10M  : %d frames (%d bytes), %u P0 edges, 0 CRC errors\n", rounds, rounds * 32, reg[6]);

    /* 4. USB Low-Speed 1.5 Mbit/s NRZI + N=6 Bit-Stuff + SE0 + CRC-16 */
    reg[3] = CTRL_IDLE;
    reg[6] = 0;
    fp_load_imem(prog_usb_ls, PROG_USB_LS_LEN);
    fp_ctrl(0x01);
    for (int r = 0; r < rounds; r++) {
        tx[0] = 8;
        tx[1] = 0xFF; /* force N=6 USB bit-stuffing */
        for (int i = 1; i < 8; i++) { rng = rng * 1664525u + 1013904223u; tx[1 + i] = (uint8_t)(rng >> 24); }
        fp_push_q(0, tx, 9);
        if (wait_q(1, 2) != 0) { fprintf(stderr, "FAIL: USB timeout\n"); return 1; }
        fp_pop_q(1, rx, 2);
        uint16_t hw = (uint16_t)rx[0] | ((uint16_t)rx[1] << 8);
        uint16_t sw = sw_usb_crc16(tx + 1, 8);
        if (hw != sw) { fprintf(stderr, "FAIL: USB CRC16 hw=%04X sw=%04X\n", hw, sw); return 1; }
    }
    printf("[PASS] USB LS 1.5 Mbit/s : %d frames (%d bytes), %u SE0 cycles, 0 CRC errors\n", rounds, rounds * 8, reg[7]);

    /* 5. Custom 16-bit Scrambled Protocol + Polymorphic LUT4 Hardware Parity */
    reg[3] = CTRL_TIE01;
    fp_load_imem(prog_lut4_cst, PROG_LUT4_CST_LEN);
    fp_ctrl(0x01);
    usleep(5000);
    for (uint32_t v = 0; v < 16; v++) {
        reg[3] = (v << 8) | 0x11u;
        uint32_t p13 = (reg[5] >> 2) & 1u;
        if (p13 != (uint32_t)__builtin_parity(v)) {
            fprintf(stderr, "FAIL: LUT4 P13 mismatch at %X\n", v);
            return 1;
        }
    }
    for (int r = 0; r < rounds; r++) {
        rng = rng * 1664525u + 1013904223u;
        tx[0] = (uint8_t)(rng >> 24);
        tx[1] = (uint8_t)(rng >> 16);
        fp_push_q(0, tx, 2);
        if (wait_q(1, 3) != 0) { fprintf(stderr, "FAIL: Custom timeout\n"); return 1; }
        fp_pop_q(1, rx, 3);
        if (rx[0] != tx[0] || rx[1] != tx[1] || rx[2] != sw_crc8(tx, 2)) {
            fprintf(stderr, "FAIL: Custom proto mismatch\n");
            return 1;
        }
    }
    printf("[PASS] LUT4 + Custom 16b : 16/16 LUT4 truth-table + %d frames, 0 errors\n", rounds);

    /* 6. CAN 2.0A 500 kbit/s (N=5 bit-stuffing + Hardware CRC-15 0x4599) */
    reg[3] = CTRL_IDLE;
    reg[6] = 0;
    fp_load_imem(prog_can_500k, PROG_CAN_500K_LEN);
    fp_ctrl(0x01);
    for (int r = 0; r < rounds; r++) {
        tx[0] = 4;
        tx[1] = 0x00; tx[2] = 0xFF; /* force both 0-stuffing & 1-stuffing */
        rng = rng * 1664525u + 1013904223u; tx[3] = (uint8_t)(rng >> 24);
        rng = rng * 1664525u + 1013904223u; tx[4] = (uint8_t)(rng >> 24);
        fp_push_q(0, tx, 5);
        if (wait_q(1, 2) != 0) { fprintf(stderr, "FAIL: CAN timeout\n"); return 1; }
        fp_pop_q(1, rx, 2);
        uint16_t hw = ((uint16_t)rx[0] << 8) | rx[1];
        uint16_t sw = sw_can_crc15(tx + 1, 4);
        if (hw != sw) { fprintf(stderr, "FAIL: CAN CRC15 hw=%04X sw=%04X\n", hw, sw); return 1; }
    }
    printf("[PASS] CAN 2.0A 500 kbit : %d frames, %u stuffed P0 edges, 0 CRC-15 errors\n", rounds, reg[6]);

    /* 7. WS2812 Addressable LED 800 kHz 1-Wire (DUAL_PWM) */
    reg[3] = CTRL_IDLE;
    reg[6] = 0;
    fp_load_imem(prog_ws2812, PROG_WS2812_LEN);
    fp_ctrl(0x01);
    for (int r = 0; r < 24; r++) {
        uint8_t b = (uint8_t)(0xA5u ^ (uint8_t)r);
        fp_push_q(0, &b, 1);
        if (wait_q(1, 1) != 0) { fprintf(stderr, "FAIL: WS2812 timeout\n"); return 1; }
        fp_pop_q(1, rx, 1);
        if (rx[0] != 0x01u) { fprintf(stderr, "FAIL: WS2812 ack=%02X\n", rx[0]); return 1; }
    }
    usleep(500);
    if (reg[6] < 24u * 16u) { fprintf(stderr, "FAIL: WS2812 edges=%u\n", reg[6]); return 1; }
    printf("[PASS] WS2812 800 kHz PWM: 24 LED bytes (192 bits), %u exact P0 edges\n", reg[6]);

    /* 8. Negative Test: Runtime Missed-Deadline Enforcement (WAIT_T sticky M flag) */
    reg[3] = CTRL_IDLE;
    fp_load_imem(prog_deadline, PROG_DEADLINE_LEN);
    fp_ctrl(0x01);
    uint8_t dl_cmds[4] = { 0x00, 0x01, 0x00, 0x02 }; /* on-time, late, sticky, CLR_M */
    uint8_t dl_res[4]  = { 0 };
    for (int i = 0; i < 4; i++) {
        fp_push_q(0, &dl_cmds[i], 1);
        if (wait_q(1, 1) != 0) { fprintf(stderr, "FAIL: deadline timeout\n"); return 1; }
        fp_pop_q(1, &dl_res[i], 1);
    }
    if ((dl_res[0] & 8u) != 0 || (dl_res[1] & 8u) == 0 || (dl_res[2] & 8u) == 0 || (dl_res[3] & 8u) != 0) {
        fprintf(stderr, "FAIL: deadline sticky M sequence [%02X %02X %02X %02X]\n",
                dl_res[0], dl_res[1], dl_res[2], dl_res[3]);
        return 1;
    }
    printf("[PASS] Deadline Negative : on-time(M=0) -> late(M=1) -> sticky(M=1) -> CLR_M(M=0)\n");

    /* 9. Corner-Case Test: DMEM Queue Overflow & Underflow Protection */
    fp_ctrl(0x06); /* halt & soft-reset */
    fp_ctrl(0x00);
    fp_write_io(0xC2, 0x00); /* Q0 = 16-byte ring */
    fp_write_io(0xC1, 0x00); /* reset Q0 ptrs */
    uint8_t ov[20], ov_rx[16];
    for (int i = 0; i < 20; i++) ov[i] = (uint8_t)(0x40 + i);
    fp_push_q(0, ov, 20);
    if (fp_qcount(0) != 16) { fprintf(stderr, "FAIL: Q0 overflow count=%u\n", fp_qcount(0)); return 1; }
    fp_pop_q(0, ov_rx, 16);
    if (memcmp(ov, ov_rx, 16) != 0) { fprintf(stderr, "FAIL: Q0 overflow corrupted data\n"); return 1; }
    fp_pop_q(0, ov_rx, 2); /* pop from empty -> must stay 0 */
    if (fp_qcount(0) != 0) { fprintf(stderr, "FAIL: Q0 underflow count=%u\n", fp_qcount(0)); return 1; }
    printf("[PASS] Queue Safety Guard: 20->16B overflow preserved + empty underflow blocked\n");

    printf("==================================================================\n");
    printf(" ALL 9 STANDALONE ON-BOARD FPGA HARDWARE TESTS PASSED!\n");
    printf("==================================================================\n");
    return 0;
}
