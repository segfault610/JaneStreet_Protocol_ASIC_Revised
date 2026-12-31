/* flexbridge: runs on Chameleon96 Linux as root to drive FlexPSM over HPS LW bridge.
 * Protocol on stdin/stdout (over SSH):
 *   'X' len(2 LE) bytes...  -> SPI transaction (CS_n low, transfer len bytes, CS_n high)
 *   'W' reg(1) val(4 LE)    -> write harness register 0..7
 *   'R' reg(1)              -> read harness register 0..7 (returns 4 LE bytes)
 */
#include <fcntl.h>
#include <stdint.h>
#include <stdio.h>
#include <sys/mman.h>
#include <unistd.h>

#define BASE 0xFF230000u
#define ID   0x4650534Du /* "FPSM" */

static volatile uint32_t *reg;

static int need(void *p, size_t n) { return fread(p, 1, n, stdin) == n; }

int main(void)
{
    static uint8_t buf[65536];
    int c, fd = open("/dev/mem", O_RDWR | O_SYNC);
    if (fd < 0) { perror("/dev/mem"); return 1; }
    reg = mmap(0, 4096, PROT_READ | PROT_WRITE, MAP_SHARED, fd, BASE);
    if (reg == MAP_FAILED) { perror("mmap"); return 1; }
    if (reg[0] != ID) {
        fprintf(stderr, "wrong FPGA image: ID is 0x%08x (expected 0x%08x)\n", reg[0], ID);
        return 1;
    }

    while ((c = getchar()) != EOF) {
        uint8_t h[5];
        if (c == 'X') {
            if (!need(h, 2)) break;
            size_t n = (size_t)h[0] | ((size_t)h[1] << 8);
            if (!need(buf, n)) break;
            uint32_t ctrl = reg[3];
            reg[3] = ctrl & ~1u; /* assert CS_n low */
            for (size_t i = 0; i < n; i++) {
                uint32_t r;
                reg[2] = buf[i];
                while ((r = reg[2]) & 256u) { }
                buf[i] = (uint8_t)r;
            }
            reg[3] = ctrl | 1u;  /* deassert CS_n high */
            fwrite(buf, 1, n, stdout);
            fflush(stdout);
        } else if (c == 'W') {
            if (!need(h, 5)) break;
            reg[h[0] & 7] = (uint32_t)h[1] | ((uint32_t)h[2] << 8) |
                            ((uint32_t)h[3] << 16) | ((uint32_t)h[4] << 24);
        } else if (c == 'R') {
            if (!need(h, 1)) break;
            uint32_t v = reg[h[0] & 7];
            uint8_t o[4] = { (uint8_t)v, (uint8_t)(v >> 8), (uint8_t)(v >> 16), (uint8_t)(v >> 24) };
            fwrite(o, 1, 4, stdout);
            fflush(stdout);
        } else {
            fprintf(stderr, "unknown request 0x%02x\n", c);
            return 1;
        }
    }
    return 0;
}
