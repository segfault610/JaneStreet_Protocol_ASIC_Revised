/*
 * Standalone On-Board C Test 1: PSM-16 Control Core (psm16_core.rbf)
 * Compile on Chameleon96: gcc -O2 -Wall -o psm16_core_test psm16_core_test.c
 * Run on Chameleon96:     ./psm16_core_test
 */
#include <fcntl.h>
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <sys/mman.h>
#include <unistd.h>

#define BASE 0xFF230000u
#define ID   0x50534D31u /* "PSM1" */

static volatile uint32_t *reg;

static void imem_wr(uint16_t addr, uint16_t word) {
    reg[3] = ((uint32_t)(addr & 0x3FFu) << 16) | (uint32_t)word;
}

int main(void) {
    int fd = open("/dev/mem", O_RDWR | O_SYNC);
    if (fd < 0) { perror("/dev/mem"); return 1; }
    reg = mmap(0, 4096, PROT_READ | PROT_WRITE, MAP_SHARED, fd, BASE);
    if (reg == MAP_FAILED) { perror("mmap"); return 1; }

    uint32_t id = reg[0];
    printf("=== FlexPSM Subsystem Test 1: PSM-16 Control Core ===\n");
    printf("Harness ID : 0x%08X (expected 0x%08X 'PSM1')\n", id, ID);
    if (id != ID) { fprintf(stderr, "FAIL: wrong RBF loaded!\n"); return 1; }

    /* Halt & soft reset core, clear cycle counter */
    reg[2] = 0x6u; /* soft_rst=1, clear_cycles=1 */
    reg[2] = 0x0u;

    /* Hand-assembled PSM-16 verification kernel:
     *   PC 0: LOAD r0, 0x35         -> 0x0035
     *   PC 1: ADD  r0, 0x12         -> 0x2812  (r0 = 0x47)
     *   PC 2: BITREV r0             -> 0x900B  (0x47=01000111 -> 11100010=0xE2)
     *   PC 3: OUT  r0, 0x10         -> 0x5810  (scratch[0] = 0xE2)
     *   PC 4: CALL sub_fn (PC 10)   -> 0xC00A
     *   PC 5: OUT  r1, 0x11         -> 0x5911  (scratch[1] = 0x5A)
     *   PC 6: WAIT_T TM0 (ev0=0x10) -> 0x7C00  (ev_bank0=0x10 already set -> sets sticky M flag!)
     *   PC 7: SET_IRQ               -> 0xE003
     *   PC 8: HALT                  -> 0xE004
     *   PC 9: NOP                   -> 0xE001
     *  PC 10: LOAD r1, 0xA5         -> 0x01A5
     *  PC 11: XOR  r1, 0xFF         -> 0x19FF  (r1 = 0x5A)
     *  PC 12: RET                   -> 0xE000
     */
    const uint16_t prog[] = {
        0x0035, 0x2812, 0x900B, 0x5810, 0xC00A, 0x5911,
        0x7C00, 0xE003, 0xE004, 0xE001, 0x01A5, 0x19FF, 0xE000
    };
    for (uint16_t i = 0; i < (uint16_t)(sizeof(prog) / sizeof(prog[0])); i++) {
        imem_wr(i, prog[i]);
    }

    /* Pre-assert TM0 flag (bit 4) so WAIT_T triggers sticky MISSED flag! */
    reg[7] = 0x0010u;
    reg[2] = 0x4u; /* clear cycle counter */
    reg[2] = 0x1u; /* RUN! */

    /* Wait for HALT (bit 14 of status) */
    uint32_t st = 0;
    for (int t = 0; t < 10000; t++) {
        st = reg[4];
        if (st & (1u << 14)) break;
    }

    uint32_t cyc   = reg[1];
    uint32_t s0_3  = reg[5];
    uint16_t pc    = (uint16_t)(st & 0x3FFu);
    uint8_t  flags = (uint8_t)((st >> 10) & 0xFu);
    int      halt  = (st >> 14) & 1;
    int      irq   = (st >> 15) & 1;
    uint8_t  sc0   = (uint8_t)(s0_3 & 0xFFu);
    uint8_t  sc1   = (uint8_t)((s0_3 >> 8) & 0xFFu);

    printf("Halted=%d PC=%u Flags=0x%X(M=%d) IRQ=%d Cycles=%u (1 boot + 12 instr * 2 = 25 exact!)\n",
           halt, pc, flags, (flags >> 3) & 1, irq, cyc);
    printf("Scratch0=0x%02X (exp 0xE2)  Scratch1=0x%02X (exp 0x5A)\n", sc0, sc1);

    if (!halt || sc0 != 0xE2 || sc1 != 0x5A || ((flags & 0x8u) == 0) || !irq || cyc != 25u) {
        fprintf(stderr, "FAIL: PSM-16 core mismatch!\n");
        return 1;
    }
    printf("PASS: PSM-16 Control Core verified on Cyclone V hardware (exact 25 cycles = 1 boot + 12*2)!\n");
    return 0;
}
