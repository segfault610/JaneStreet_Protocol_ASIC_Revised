/*
 * Standalone On-Board C Test 3: WireFabric Shifter + Fractional Timer + Pin Matrix
 * Compile on Chameleon96: gcc -O2 -Wall -o wirefab_shifter_timer_test wirefab_shifter_timer_test.c
 * Run on Chameleon96:     ./wirefab_shifter_timer_test
 */
#include <fcntl.h>
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <sys/mman.h>
#include <unistd.h>

#define BASE 0xFF230000u
#define ID   0x57464142u /* "WFAB" */

static volatile uint32_t *reg;

static void sh_wr(uint8_t a, uint8_t v) { reg[2] = ((uint32_t)(a & 0xFu) << 8) | v; }
static void tm_wr(uint8_t a, uint8_t v) { reg[3] = ((uint32_t)(a & 0xFu) << 8) | v; }
static void pm_wr(uint8_t a, uint8_t v) { reg[4] = ((uint32_t)(a & 0x1Fu) << 8) | v; }

int main(void) {
    int fd = open("/dev/mem", O_RDWR | O_SYNC);
    if (fd < 0) { perror("/dev/mem"); return 1; }
    reg = mmap(0, 4096, PROT_READ | PROT_WRITE, MAP_SHARED, fd, BASE);
    if (reg == MAP_FAILED) { perror("mmap"); return 1; }

    uint32_t id = reg[0];
    printf("=== FlexPSM Subsystem Test 3: WireFabric Shifter + Timer + Pin Matrix ===\n");
    printf("Harness ID : 0x%08X (expected 0x%08X 'WFAB')\n", id, ID);
    if (id != ID) { fprintf(stderr, "FAIL: wrong RBF loaded!\n"); return 1; }

    /* Reset subsystem */
    reg[5] = (1u << 17) | 0x1FFFu;
    reg[5] = (1u << 16) | 0x1FFFu; /* external pin override enabled */

    /* 1. Polymorphic LUT4 Truth-Table Sweep (4-input XOR = 0x6996 on P0..P3 -> P13) */
    sh_wr(0x6, 0x10); /* in0=P0, in1=P1 */
    sh_wr(0x7, 0x32); /* in2=P2, in3=P3 */
    sh_wr(0x3, 0x69);
    sh_wr(0x2, 0x96);
    sh_wr(0x0, 0x07); /* SMOD=3, LUT4_EN=1 */
    pm_wr(0x08, 0x4B); /* P13 = OUT_LUT0 (11) */
    for (uint32_t v = 0; v < 16; v++) {
        reg[5] = (1u << 16) | v;
        (void)reg[1]; (void)reg[1]; /* settle 2-FF sync */
        uint32_t live = reg[6];
        uint32_t got_lut = (live >> 1) & 1u;
        uint32_t got_p13 = (live >> 24) & 1u;
        uint32_t exp = (uint32_t)__builtin_parity(v);
        if (got_lut != exp || got_p13 != exp) {
            fprintf(stderr, "FAIL LUT4 at %X: lut=%u p13=%u exp=%u\n", v, got_lut, got_p13, exp);
            return 1;
        }
    }
    printf("Polymorphic LUT4    : 16/16 truth-table inputs verified (P0..P3 -> P13)\n");

    /* 2. Open-Drain Safety Proof on Hardware (P0 = TM0 with OD_EN=1) */
    pm_wr(0x00, 0x55); /* P0: OUT_SEL=TM0(5), OD_EN=1, OE_EN=1 */
    tm_wr(0x1, 0x00);  /* PINSEL=P0, manual trigger */
    tm_wr(0x2, 0x09);  /* div=9 -> 10 cycles/half-bit */
    tm_wr(0x3, 0xFF);  /* continuous */
    tm_wr(0x0, 0x11);  /* TMOD=1, STRETCH_EN=1 */
    /* Hold P0 LOW externally -> I2C clock stretch MUST pause timer! */
    reg[5] = (1u << 16) | 0x0000u;
    reg[7] = 0;        /* clear rise counter */
    tm_wr(0x7, 0x01);  /* SW start */
    usleep(1000);
    uint32_t r_stretched = reg[7];
    /* Verify open-drain: uio_out[0] MUST remain 0! */
    uint32_t live_st = reg[6];
    if ((live_st >> 8) & 1u) {
        fprintf(stderr, "FAIL: Open-drain P0 drove uio_out=1!\n");
        return 1;
    }
    /* Release P0 HIGH -> timer MUST run freely! */
    reg[5] = (1u << 16) | 0x0001u;
    usleep(2000);
    uint32_t r_running = reg[7];
    printf("I2C Clock Stretch   : paused=%u rises (held low), resumed=%u rises (released)\n",
           r_stretched, r_running);
    if (r_stretched > 2 || r_running < 1000) {
        fprintf(stderr, "FAIL: I2C stretch pause/resume check failed!\n");
        return 1;
    }
    printf("Open-Drain Check    : uio_out[0]=0 confirmed under active TM0 toggling\n");
    printf("PASS: WireFabric Shifter, Timer, Stretch, LUT4 & Pin Matrix verified on Cyclone V!\n");
    return 0;
}
