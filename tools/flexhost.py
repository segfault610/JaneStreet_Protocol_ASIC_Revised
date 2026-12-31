#!/usr/bin/env python3
"""
FlexPSM Host SPI Client Driver (tools/flexhost.py).

Shared identically by:
  - Cocotb RTL & Gate-Level testbenches
  - Chameleon96 FPGA board runner (fpga/run_board.py)
  - Real Tiny Tapeout demo board host

SPI Mode 0 Command Set:
  0x00       GET_ID         -> 4 bytes: b'FPSM'
  0x01       GET_STATUS     -> 5 bytes: status, pc_lo, pc_hi, q0_cnt, q1_cnt
  0x02       SET_CTRL       -> 1 byte:  {5'b0, irq_clr, soft_rst, run}
  0x10       WRITE_IMEM     -> addr_lo, addr_hi, (word_lo, word_hi)*
  0x11       READ_IMEM      -> addr_lo, addr_hi, dummy, (word_lo, word_hi)*
  0x20|q     PUSH_QUEUE(q)  -> bytes...
  0x30|q     POP_QUEUE(q)   -> dummy, bytes...
  0x40       GET_QCOUNTS    -> 8 bytes: q0..q7 counts
  0x50       WRITE_DMEM_RAW -> addr_lo, addr_hi, bytes...
  0x51       READ_DMEM_RAW  -> addr_lo, addr_hi, dummy, bytes...
  0x60       WRITE_IO       -> port8, val8
  0x61       READ_IO        -> port8, dummy, val8
"""
from __future__ import annotations

from typing import Callable, Iterable, List, Sequence


class FlexHost:
    def __init__(self, xfer_fn: Callable[[bytes], bytes]):
        self.xfer = xfer_fn

    def get_id(self) -> bytes:
        return self.xfer(bytes([0x00, 0, 0, 0, 0]))[1:5]

    def get_status(self) -> dict:
        r = self.xfer(bytes([0x01, 0, 0, 0, 0, 0]))
        st = r[1]
        return {
            "raw": st,
            "halted": bool(st & 0x80),
            "running": bool(st & 0x40),
            "missed": bool(st & 0x20),
            "irq": bool(st & 0x10),
            "q1_ne": bool(st & 0x08),
            "q0_nf": bool(st & 0x04),
            "pc": r[2] | ((r[3] & 0x03) << 8),
            "q0_count": r[4],
            "q1_count": r[5],
        }

    def set_ctrl(self, run: bool = False, soft_reset: bool = False, irq_clr: bool = False) -> None:
        v = (1 if run else 0) | (2 if soft_reset else 0) | (4 if irq_clr else 0)
        self.xfer(bytes([0x02, v]))

    def halt(self) -> None:
        self.set_ctrl(run=False)

    def reset_and_halt(self) -> None:
        self.set_ctrl(run=False, soft_reset=True, irq_clr=True)
        self.set_ctrl(run=False, soft_reset=False, irq_clr=False)

    def run(self) -> None:
        self.set_ctrl(run=True)

    def load_imem(self, words: Sequence[int], base_addr: int = 0) -> None:
        self.halt()
        # Send in chunks of up to 128 words to keep SPI frames manageable
        chunk = 128
        for off in range(0, len(words), chunk):
            addr = base_addr + off
            sub = words[off : off + chunk]
            buf = bytearray([0x10, addr & 0xFF, (addr >> 8) & 0x03])
            for w in sub:
                buf.append(w & 0xFF)
                buf.append((w >> 8) & 0xFF)
            self.xfer(bytes(buf))

    def read_imem(self, count: int, base_addr: int = 0) -> List[int]:
        out: List[int] = []
        chunk = 128
        for off in range(0, count, chunk):
            n = min(chunk, count - off)
            addr = base_addr + off
            tx = bytes([0x11, addr & 0xFF, (addr >> 8) & 0x03, 0]) + bytes(2 * n)
            rx = self.xfer(tx)[4:]
            for i in range(n):
                out.append(rx[2 * i] | (rx[2 * i + 1] << 8))
        return out

    def push_queue(self, q: int, data: bytes) -> None:
        if not data:
            return
        self.xfer(bytes([0x20 | (q & 7)]) + data)

    def pop_queue(self, q: int, count: int) -> bytes:
        if count <= 0:
            return b""
        rx = self.xfer(bytes([0x30 | (q & 7), 0]) + bytes(count))
        return rx[2:]

    def get_qcounts(self) -> List[int]:
        return list(self.xfer(bytes([0x40]) + bytes(8))[1:9])

    def write_dmem_raw(self, addr: int, data: bytes) -> None:
        self.xfer(bytes([0x50, addr & 0xFF, (addr >> 8) & 0x07]) + data)

    def read_dmem_raw(self, addr: int, count: int) -> bytes:
        rx = self.xfer(bytes([0x51, addr & 0xFF, (addr >> 8) & 0x07, 0]) + bytes(count))
        return rx[4:]

    def write_io(self, port: int, val: int) -> None:
        self.xfer(bytes([0x60, port & 0xFF, val & 0xFF]))

    def read_io(self, port: int) -> int:
        return self.xfer(bytes([0x61, port & 0xFF, 0, 0]))[3]
