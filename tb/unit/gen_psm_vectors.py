#!/usr/bin/env python3
"""
Generate randomized + directed PSM-16 differential test vectors using tools/flexsim.py.
Outputs tb/unit/psm_vectors.mem (imem words + expected cycle-by-cycle trace).
"""
import os
import random
import sys

ROOT = os.path.dirname(os.path.dirname(os.path.dirname(os.path.abspath(__file__))))
sys.path.insert(0, os.path.join(ROOT, "tools"))
from flexsim import PSM16Golden  # noqa: E402


def gen_program(rng: random.Random, length: int = 120):
    words = []
    # Start by loading random initial values into r0..r7
    for r in range(8):
        imm = rng.randint(0, 255)
        words.append((0 << 11) | (r << 8) | imm)

    for pc in range(8, length - 1):
        kind = rng.choice(["alu_imm", "alu_reg", "shift", "io", "dmem", "jump", "call_ret", "sys"])
        rx = rng.randint(0, 7)
        ry = rng.randint(0, 7)
        imm = rng.randint(0, 255)
        if kind == "alu_imm":
            op = rng.randint(0, 9)
            words.append((op << 11) | (rx << 8) | imm)
        elif kind == "alu_reg":
            op = rng.randint(0, 9)
            words.append((0b10000 << 11) | (rx << 8) | (ry << 5) | op)
        elif kind == "shift":
            s = rng.randint(0, 14)
            words.append((0b10010 << 11) | (rx << 8) | s)
        elif kind == "io":
            # Use scratch ports 0x10..0x17
            port = 0x10 + rng.randint(0, 7)
            d = rng.randint(0, 1)
            words.append(((0b01010 | d) << 11) | (rx << 8) | port)
        elif kind == "dmem":
            q = rng.randint(0, 3)
            a = rng.randint(0, 1)
            d = rng.randint(0, 1)
            words.append(((0b01100 | d) << 11) | (rx << 8) | (a << 3) | q)
        elif kind == "jump":
            ccc = rng.randint(1, 7)  # conditional forward jump to avoid infinite loops
            tgt = min(length - 1, pc + rng.randint(1, 5))
            words.append((0b101 << 13) | (ccc << 10) | tgt)
        elif kind == "call_ret":
            # Small self-contained subroutine call at end of program
            words.append((0b110 << 13) | (0 << 10) | (length + 2))
        else:
            sys_op = rng.choice([1, 2, 5, 6, 7, 8])  # NOP, CLR_M, SET_E, CLR_E, CLR_C, SET_C
            words.append((0b111 << 13) | sys_op)

    # HALT at end of main
    words.append((0b111 << 13) | 4)
    words.append((0b111 << 13) | 1)  # NOP pad
    # Subroutine at length+2: INC r0; XOR r0, 0x5A; RET
    words.append((0b10010 << 11) | (0 << 8) | 13)
    words.append((3 << 11) | (0 << 8) | 0x5A)
    words.append((0b111 << 13) | 0)
    return words


def main():
    seed = int(sys.argv[1]) if len(sys.argv) > 1 else 42
    n_progs = int(sys.argv[2]) if len(sys.argv) > 2 else 30
    rng = random.Random(seed)
    out_dir = os.path.dirname(os.path.abspath(__file__))

    with open(os.path.join(out_dir, "psm_vectors.txt"), "w") as f:
        f.write(f"{n_progs}\n")
        for p in range(n_progs):
            words = gen_program(rng, 96)
            sim = PSM16Golden(words)
            scratch = [0] * 8
            queues = [[(q * 17 + i) & 0xFF for i in range(64)] for q in range(4)]

            def io_r(addr):
                return scratch[addr & 7] if 0x10 <= addr <= 0x17 else 0

            def io_w(addr, val):
                if 0x10 <= addr <= 0x17:
                    scratch[addr & 7] = val & 0xFF

            def q_ld(q, inc):
                q &= 3
                val = queues[q][0] if queues[q] else 0
                if inc and queues[q]:
                    queues[q].pop(0)
                return val

            def q_st(q, inc, val):
                q &= 3
                if inc:
                    queues[q].append(val & 0xFF)
                elif queues[q]:
                    queues[q][-1] = val & 0xFF

            # Run 400 cycles and record cycle-exact (pc, flags, r0..r7, halted)
            f.write(f"{len(words)}\n")
            for w in words:
                f.write(f"{w:04x}\n")
            steps = 300
            f.write(f"{steps}\n")
            for _ in range(steps):
                sim.step(True, io_r, io_w, q_ld, q_st, [0, 0, 0, 0], 0)
                flags = (sim.m << 3) | (sim.e << 2) | (sim.c << 1) | sim.z
                reg_hex = "".join(f"{r:02x}" for r in reversed(sim.regs))
                f.write(f"{sim.pc:03x} {flags:01x} {int(sim.halted)} {reg_hex}\n")
    print(f"Generated {n_progs} differential programs ({n_progs * 300} cycles)")


if __name__ == "__main__":
    main()
