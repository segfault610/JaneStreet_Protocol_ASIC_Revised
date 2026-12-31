#!/usr/bin/env python3
"""
FlexPSM Cycle-Accurate Golden Reference Simulator (tools/flexsim.py).

Models the PSM-16 core (2-cycle T-state fetch/exec, 8 regs, 8-deep call stack,
flags Z/C/E/M, DMEM queues, scratch/IO) bit-exact and cycle-exact against RTL
for differential verification.
"""
from __future__ import annotations

from dataclasses import dataclass, field
from typing import Callable, List, Optional


def bitrev8(v: int) -> int:
    r = 0
    for i in range(8):
        if v & (1 << i):
            r |= 1 << (7 - i)
    return r


def parity8(v: int) -> int:
    p = 0
    for i in range(8):
        p ^= (v >> i) & 1
    return p


class PSM16Golden:
    """Cycle-exact golden model of flex_psm16.sv."""

    S_FETCH = 0
    S_EXEC = 1
    S_LD_WB = 2
    S_WAIT = 3

    def __init__(self, imem: List[int]):
        self.imem = list(imem) + [0] * (1024 - len(imem))
        self.reset()

    def reset(self):
        self.state = self.S_FETCH
        self.pc = 0
        self.regs = [0] * 8
        self.stack = [0] * 8
        self.sp = 0
        self.z = 0
        self.c = 0
        self.e = 0
        self.m = 0
        self.halted = False
        self.irq_pulse = False
        self.imem_rdata = 0
        self.imem_prefetched = False
        self.ld_dst = 0
        self.wait_is_t = False
        self.wait_ccc = 0
        self.wait_mask = 0
        self.cycles = 0

    def _cond(self, ccc: int) -> bool:
        if ccc == 0:
            return True
        if ccc == 1:
            return self.z == 1
        if ccc == 2:
            return self.z == 0
        if ccc == 3:
            return self.c == 1
        if ccc == 4:
            return self.c == 0
        if ccc == 5:
            return self.e == 1
        if ccc == 6:
            return self.e == 0
        return self.m == 1

    def _eval_wait(self, is_t: bool, ccc: int, mask: int,
                   ev_banks: List[int], pin_in: int) -> tuple[bool, bool, Optional[int]]:
        """Returns (wake, set_e_val_or_none, auto_clr_tm_or_none)."""
        if not is_t:
            bank = ccc
            if bank == 0:
                wake = (ev_banks[0] & mask) != 0
            elif bank == 1:
                wake = (ev_banks[1] & mask) != 0
            elif bank == 2:
                wake = (ev_banks[2] & mask) != 0
            elif bank == 3:
                wake = (ev_banks[0] & mask) == 0
            elif bank == 4:
                wake = (ev_banks[3] & mask) != 0
            elif bank == 5:
                wake = ((pin_in & 0xFF) & mask) != 0
            elif bank == 6:
                wake = (((~pin_in) & 0xFF) & mask) != 0
            else:
                wake = (((pin_in >> 8) & 0x1F) & (mask & 0x1F)) != 0
            return wake, False, None
        else:
            tm = ccc & 3
            aclr = (ccc >> 2) & 1
            tm_hit = bool((ev_banks[0] >> (4 + tm)) & 1)
            ev_hit = (ev_banks[0] & mask) != 0
            if tm_hit or ev_hit:
                clr_tm = tm if (aclr and tm_hit) else None
                return True, (not tm_hit), clr_tm
            return False, False, None

    def step(
        self,
        run: bool,
        io_read: Callable[[int], int],
        io_write: Callable[[int, int], None],
        dmem_ld: Callable[[int, int], int],
        dmem_st: Callable[[int, int, int], None],
        ev_banks: List[int],
        pin_in: int = 0,
        tm_clear: Optional[Callable[[int], None]] = None,
    ) -> None:
        self.irq_pulse = False
        if not run or self.halted:
            return
        self.cycles += 1

        if self.state == self.S_FETCH:
            if not self.imem_prefetched:
                self.imem_prefetched = True
                return
            self.imem_rdata = self.imem[self.pc & 0x3FF]
            self.imem_prefetched = False
            self.state = self.S_EXEC
            return

        if self.state == self.S_LD_WB:
            self.regs[self.ld_dst] = self._dmem_rdata & 0xFF
            self.imem_rdata = self.imem[self.pc & 0x3FF]
            self.imem_prefetched = False
            self.state = self.S_EXEC
            return

        if self.state == self.S_WAIT:
            wake, early_e, clr_tm = self._eval_wait(
                self.wait_is_t, self.wait_ccc, self.wait_mask, ev_banks, pin_in
            )
            if wake:
                if self.wait_is_t:
                    self.e = 1 if early_e else 0
                    if clr_tm is not None and tm_clear:
                        tm_clear(clr_tm)
                self.imem_rdata = self.imem[self.pc & 0x3FF]
                self.imem_prefetched = False
                self.state = self.S_EXEC
            return

        # S_EXEC: pre-fetches next instruction on exit
        self.imem_prefetched = True
        ins = self.imem_rdata
        top3 = (ins >> 13) & 0x7
        op5 = (ins >> 11) & 0x1F
        rx = (ins >> 8) & 0x7
        ry = (ins >> 5) & 0x7
        imm8 = ins & 0xFF
        next_pc = (self.pc + 1) & 0x3FF

        def do_alu(aop: int, a: int, b: int):
            if aop == 0:  # LOAD
                self.regs[rx] = b & 0xFF
            elif aop == 1:  # AND
                res = a & b
                self.regs[rx] = res
                self.z, self.c = int(res == 0), 0
            elif aop == 2:  # OR
                res = a | b
                self.regs[rx] = res
                self.z, self.c = int(res == 0), 0
            elif aop == 3:  # XOR
                res = a ^ b
                self.regs[rx] = res
                self.z, self.c = int(res == 0), 0
            elif aop == 4:  # TEST
                res = a & b
                self.z, self.c = int(res == 0), parity8(res)
            elif aop == 5:  # ADD
                s = a + b
                self.regs[rx] = s & 0xFF
                self.z, self.c = int((s & 0xFF) == 0), int(s > 0xFF)
            elif aop == 6:  # ADDC
                s = a + b + self.c
                self.regs[rx] = s & 0xFF
                self.z, self.c = int((s & 0xFF) == 0), int(s > 0xFF)
            elif aop == 7:  # SUB
                s = a - b
                self.regs[rx] = s & 0xFF
                self.z, self.c = int((s & 0xFF) == 0), int(s < 0)
            elif aop == 8:  # SUBC
                s = a - b - self.c
                self.regs[rx] = s & 0xFF
                self.z, self.c = int((s & 0xFF) == 0), int(s < 0)
            elif aop == 9:  # CMP
                s = a - b
                self.z, self.c = int((s & 0xFF) == 0), int(s < 0)

        if op5 <= 9:  # ALU_IMM
            do_alu(op5, self.regs[rx], imm8)
            self.pc = next_pc
            self.state = self.S_FETCH
        elif op5 == 0b01010:  # IN imm
            self.regs[rx] = io_read(imm8) & 0xFF
            self.pc = next_pc
            self.state = self.S_FETCH
        elif op5 == 0b01011:  # OUT imm
            io_write(imm8, self.regs[rx])
            self.pc = next_pc
            self.state = self.S_FETCH
        elif op5 == 0b01100:  # LD rX, Q[q]
            q = ins & 0x7
            a = (ins >> 3) & 1
            self._dmem_rdata = dmem_ld(q, a) & 0xFF
            self.ld_dst = rx
            self.pc = next_pc
            self.state = self.S_LD_WB
        elif op5 == 0b01101:  # ST rX, Q[q]
            q = ins & 0x7
            a = (ins >> 3) & 1
            dmem_st(q, a, self.regs[rx])
            self.pc = next_pc
            self.state = self.S_FETCH
        elif op5 in (0b01110, 0b01111):  # WAIT / WAIT_T
            is_t = (op5 == 0b01111)
            ccc = rx
            self.pc = next_pc
            wake, early_e, clr_tm = self._eval_wait(is_t, ccc, imm8, ev_banks, pin_in)
            if wake:
                if is_t:
                    tm = ccc & 3
                    if (ev_banks[0] >> (4 + tm)) & 1:
                        self.m = 1  # Already expired when WAIT_T executed!
                    self.e = 1 if early_e else 0
                    if clr_tm is not None and tm_clear:
                        tm_clear(clr_tm)
                self.state = self.S_FETCH
            else:
                self.wait_is_t = is_t
                self.wait_ccc = ccc
                self.wait_mask = imm8
                self.state = self.S_WAIT
        elif op5 == 0b10000:  # ALU_REG
            do_alu(ins & 0xF, self.regs[rx], self.regs[ry])
            self.pc = next_pc
            self.state = self.S_FETCH
        elif op5 == 0b10001:  # IO_IND
            if ins & 1:
                io_write(self.regs[ry], self.regs[rx])
            else:
                self.regs[rx] = io_read(self.regs[ry]) & 0xFF
            self.pc = next_pc
            self.state = self.S_FETCH
        elif op5 == 0b10010:  # SHIFT / UNARY
            s = ins & 0x1F
            v = self.regs[rx]
            if s == 0:    # SL0
                self.c, res = (v >> 7) & 1, (v << 1) & 0xFF
            elif s == 1:  # SL1
                self.c, res = (v >> 7) & 1, ((v << 1) | 1) & 0xFF
            elif s == 2:  # SLX
                self.c, res = (v >> 7) & 1, ((v << 1) | (v & 1)) & 0xFF
            elif s == 3:  # SLA
                self.c, res = (v >> 7) & 1, ((v << 1) | self.c) & 0xFF
            elif s == 4:  # RL
                self.c, res = (v >> 7) & 1, ((v << 1) | ((v >> 7) & 1)) & 0xFF
            elif s == 5:  # SR0
                self.c, res = v & 1, v >> 1
            elif s == 6:  # SR1
                self.c, res = v & 1, (v >> 1) | 0x80
            elif s == 7:  # SRX
                self.c, res = v & 1, (v >> 1) | (v & 0x80)
            elif s == 8:  # SRA
                self.c, res = v & 1, (v >> 1) | (self.c << 7)
            elif s == 9:  # RR
                self.c, res = v & 1, (v >> 1) | ((v & 1) << 7)
            elif s == 10:  # SWAP
                res = ((v & 0xF) << 4) | (v >> 4)
            elif s == 11:  # BITREV
                res = bitrev8(v)
            elif s == 12:  # NOT
                res = (~v) & 0xFF
            elif s == 13:  # INC
                t = v + 1
                self.c, res = int(t > 0xFF), t & 0xFF
            elif s == 14:  # DEC
                t = v - 1
                self.c, res = int(t < 0), t & 0xFF
            else:
                res = v
            self.regs[rx] = res
            self.z = int(res == 0)
            self.pc = next_pc
            self.state = self.S_FETCH
        elif top3 == 0b101:  # JUMP
            ccc = (ins >> 10) & 7
            self.pc = (ins & 0x3FF) if self._cond(ccc) else next_pc
            self.state = self.S_FETCH
        elif top3 == 0b110:  # CALL
            ccc = (ins >> 10) & 7
            if self._cond(ccc):
                self.stack[self.sp & 7] = next_pc
                self.sp = (self.sp + 1) & 7
                self.pc = ins & 0x3FF
            else:
                self.pc = next_pc
            self.state = self.S_FETCH
        elif top3 == 0b111:  # RET / SYS
            ccc = (ins >> 10) & 7
            ssss = ins & 0xF
            if ssss == 0:  # RET
                if self._cond(ccc):
                    self.sp = (self.sp - 1) & 7
                    self.pc = self.stack[self.sp]
                else:
                    self.pc = next_pc
            elif ssss == 1:  # NOP
                self.pc = next_pc
            elif ssss == 2:  # CLR_M
                self.m = 0
                self.pc = next_pc
            elif ssss == 3:  # SET_IRQ
                self.irq_pulse = True
                self.pc = next_pc
            elif ssss == 4:  # HALT
                self.halted = True
                self.pc = next_pc
            elif ssss == 5:  # SET_E
                self.e = 1
                self.pc = next_pc
            elif ssss == 6:  # CLR_E
                self.e = 0
                self.pc = next_pc
            elif ssss == 7:  # CLR_C
                self.c = 0
                self.pc = next_pc
            elif ssss == 8:  # SET_C
                self.c = 1
                self.pc = next_pc
            else:
                self.pc = next_pc
            self.state = self.S_FETCH
        else:
            self.pc = next_pc
            self.state = self.S_FETCH
