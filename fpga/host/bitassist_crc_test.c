/*
 * Standalone On-Board C Test 2: Bit-Assist CRC Engine (bitassist_crc.rbf)
 * Compile on Chameleon96: gcc -O2 -Wall -o bitassist_crc_test bitassist_crc_test.c
 * Run on Chameleon96:     ./bitassist_crc_test
 */
#include <fcntl.h>
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <sys/mman.h>
#include <unistd.h>

#define BASE 0xFF230000u
#define ID   0x42415354u /* "BAST" */

static volatile uint32_t *reg;

static void ba_wr(uint8_t addr, uint8_t val) {
    reg[2] = ((uint32_t)(addr & 0x1Fu) << 8) | val;
}

static uint8_t ba_rd(uint8_t addr) {
    reg[3] = (uint32_t)(addr & 0x1Fu);
    return (uint8_t)(reg[3] & 0xFFu);
}

static uint32_t ba_read_crc32(void) {
    uint32_t b0 = ba_rd(0x08), b1 = ba_rd(0x09), b2 = ba_rd(0x0A), b3 = ba_rd(0x0B);
    return b0 | (b1 << 8) | (b2 << 16) | (b3 << 24);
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

static uint16_t sw_can_crc15(const uint8_t *buf, size_t n) {
    uint16_t crc = 0u;
    for (size_t i = 0; i < n; i++) {
        for (int b = 7; b >= 0; b--) {
            int fb = ((crc >> 14) ^ ((buf[i] >> b) & 1)) & 1;
            crc = (uint16_t)(((crc << 1) & 0x7FFFu) ^ (fb ? 0x4599u : 0u));
        }
    }
    return crc;
}

int main(void) {
    int fd = open("/dev/mem", O_RDWR | O_SYNC);
    if (fd < 0) { perror("/dev/mem"); return 1; }
    reg = mmap(0, 4096, PROT_READ | PROT_WRITE, MAP_SHARED, fd, BASE);
    if (reg == MAP_FAILED) { perror("mmap"); return 1; }

    uint32_t id = reg[0];
    printf("=== FlexPSM Subsystem Test 2: Bit-Assist Parameterized CRC ===\n");
    printf("Harness ID : 0x%08X (expected 0x%08X 'BAST')\n", id, ID);
    if (id != ID) { fprintf(stderr, "FAIL: wrong RBF loaded!\n"); return 1; }

    reg[5] = 1u; reg[5] = 0u;

    /* 1. IEEE 802.3 CRC-32 ("123456789" -> 0xCBF43926) */
    ba_wr(0x04, 0x20); ba_wr(0x05, 0x83); ba_wr(0x06, 0xB8); ba_wr(0x07, 0xED);
    ba_wr(0x02, 0x7Fu); /* width=32, lsb=1, xor_out=1 */
    ba_wr(0x03, 0x02u); /* load ones */
    const uint8_t tv[] = "123456789";
    for (int i = 0; i < 9; i++) reg[6] = tv[i];
    uint32_t got32 = ba_read_crc32();
    printf("CRC-32('123456789') : 0x%08X (exp 0xCBF43926)\n", got32);
    if (got32 != 0xCBF43926u) { fprintf(stderr, "FAIL CRC-32 vector!\n"); return 1; }

    /* 2. 1,000 random frames CRC-32 soak */
    uint32_t seed = 0x12345678u;
    uint8_t frame[64];
    for (int f = 0; f < 1000; f++) {
        ba_wr(0x03, 0x02u);
        for (int i = 0; i < 64; i++) {
            seed = seed * 1664525u + 1013904223u;
            frame[i] = (uint8_t)(seed >> 24);
            reg[6] = frame[i];
        }
        uint32_t hw = ba_read_crc32(), sw = sw_crc32(frame, 64);
        if (hw != sw) { fprintf(stderr, "FAIL CRC-32 frame %d: hw=%08X sw=%08X\n", f, hw, sw); return 1; }
    }
    printf("CRC-32 Random Soak  : 1,000 frames (64,000 bytes), 0 mismatches\n");

    /* 3. USB CRC-16 (poly 0xA001 reflected) */
    ba_wr(0x04, 0x01); ba_wr(0x05, 0xA0); ba_wr(0x06, 0x00); ba_wr(0x07, 0x00);
    ba_wr(0x02, 0x6Fu); /* width=16, lsb=1, xor_out=1 */
    ba_wr(0x03, 0x02u);
    for (int i = 0; i < 16; i++) reg[6] = frame[i];
    uint16_t hw16 = (uint16_t)(ba_read_crc32() & 0xFFFFu), sw16 = sw_usb_crc16(frame, 16);
    printf("USB CRC-16          : 0x%04X (exp 0x%04X)\n", hw16, sw16);
    if (hw16 != sw16) { fprintf(stderr, "FAIL USB CRC-16!\n"); return 1; }

    /* 4. CAN CRC-15 (poly 0x4599 MSB-first) */
    ba_wr(0x04, 0x99); ba_wr(0x05, 0x45); ba_wr(0x06, 0x00); ba_wr(0x07, 0x00);
    ba_wr(0x02, 0x0Eu); /* width=15, lsb=0, xor_out=0 */
    ba_wr(0x03, 0x04u); /* load zero */
    for (int i = 0; i < 8; i++) reg[6] = frame[i];
    uint16_t hw15 = (uint16_t)(ba_read_crc32() & 0x7FFFu), sw15 = sw_can_crc15(frame, 8);
    printf("CAN CRC-15          : 0x%04X (exp 0x%04X)\n", hw15, sw15);
    if (hw15 != sw15) { fprintf(stderr, "FAIL CAN CRC-15!\n"); return 1; }

    printf("PASS: Bit-Assist CRC-32 / USB CRC-16 / CAN CRC-15 verified on Cyclone V hardware!\n");
    return 0;
}
