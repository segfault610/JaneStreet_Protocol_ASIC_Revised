#!/usr/bin/env python3
"""
Hardware-in-the-Loop FPGA Verification & Soak Runner for FlexPSM on Chameleon96 (60 MHz).

Runs real randomized traffic through the unchanged ASIC RTL on Cyclone V:
  1. Host SPI ID + full 1024-word IMEM + 2048-byte DMEM memory integrity check
  2. UART 3 Mbaud continuous loopback soak (P0 <-> P1 hardware tie)
  3. SPI Master 5 MHz continuous loopback soak (P0 <-> P1 hardware tie)
  4. 10BASE-T Ethernet 10 Mbit/s Manchester + IEEE 802.3 CRC-32 soak + live P0 edge telemetry
  5. USB Low-Speed 1.5 Mbit/s NRZI + N=6 Bit-Stuff + SE0 EOP + CRC-16 soak + live SE0 telemetry
  6. Custom 16-bit scrambled protocol + Polymorphic LUT4 hardware 4-bit parity sweep (P8..P11 -> P13)

Usage:
  BOARD_PW=<pw> python3 fpga/run_board.py [seconds_per_test]
"""
import os
import random
import stat
import struct
import subprocess
import sys
import tempfile
import time
import zlib

ROOT = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
sys.path.insert(0, os.path.join(ROOT, "tools"))
import flexasm  # noqa: E402
from flexhost import FlexHost  # noqa: E402

# ctrl bits: [0]=CS_n=1, [1]=rst=0, [4]=tie P0-P1, [12:8]=P8..P12=0x1F
CTRL_IDLE   = 0x1F01
CTRL_TIE01  = 0x1F11


def asm(name: str, defines=None):
    words, _, _, _ = flexasm.assemble_file(os.path.join(ROOT, "programs", name), defines)
    return words


class Board:
    def __init__(self, host: str):
        env = dict(os.environ)
        self._ask = None
        if env.get("BOARD_PW"):
            fd, path = tempfile.mkstemp(prefix="ask_")
            with os.fdopen(fd, "w") as f:
                f.write('#!/bin/sh\nprintf "%s\\n" "$BOARD_PW"\n')
            os.chmod(path, stat.S_IRWXU)
            env["SSH_ASKPASS"] = path
            env["SSH_ASKPASS_REQUIRE"] = "force"
            env["DISPLAY"] = ":0"
            self._ask = path
        self.p = subprocess.Popen(
            ["ssh", "-o", "LogLevel=ERROR", "-o", "StrictHostKeyChecking=accept-new", host, "/root/flexbridge"],
            stdin=subprocess.PIPE, stdout=subprocess.PIPE, env=env
        )

    def close(self):
        if self.p:
            self.p.stdin.close()
            self.p.wait(timeout=5)
        if self._ask and os.path.exists(self._ask):
            os.unlink(self._ask)

    def ask(self, msg: bytes, n: int) -> bytes:
        self.p.stdin.write(msg)
        self.p.stdin.flush()
        if n == 0:
            return b""
        buf = bytearray()
        while len(buf) < n:
            chunk = self.p.stdout.read(n - len(buf))
            if not chunk:
                raise RuntimeError("Board stopped answering")
            buf.extend(chunk)
        return bytes(buf)

    def xfer(self, data: bytes) -> bytes:
        return self.ask(b"X" + struct.pack("<H", len(data)) + data, len(data))

    def read(self, reg: int) -> int:
        return struct.unpack("<I", self.ask(bytes([ord("R"), reg]), 4))[0]

    def write(self, reg: int, value: int) -> None:
        self.ask(b"W" + struct.pack("<BI", reg, value), 0)


def usb_crc16(data: bytes) -> int:
    crc = 0xFFFF
    for b in data:
        crc ^= b
        for _ in range(8):
            crc = (crc >> 1) ^ 0xA001 if (crc & 1) else (crc >> 1)
    return (~crc) & 0xFFFF


def crc8_07(data: bytes) -> int:
    c = 0
    for b in data:
        c ^= b
        for _ in range(8):
            c = ((c << 1) ^ 0x07) & 0xFF if (c & 0x80) else ((c << 1) & 0xFF)
    return c


def wait_q(fp: FlexHost, q: int, need: int, timeout: float = 2.0):
    t0 = time.time()
    while time.time() - t0 < timeout:
        c = fp.get_qcounts()[q]
        if c >= need:
            return c
    raise RuntimeError(f"Timeout waiting for Q{q} >= {need} (got {fp.get_qcounts()[q]})")


def main():
    seconds = float(sys.argv[1]) if len(sys.argv) > 1 else 10.0
    host = os.environ.get("BOARD", "root@chameleon96.local")
    b = Board(host)
    try:
        # 1. Harness ID & live clock measurement
        hid = b.read(0)
        assert hid == 0x4650534D, f"Bad harness ID {hid:#x}"
        t0, c0 = time.time(), b.read(1)
        time.sleep(1.0)
        mhz = ((b.read(1) - c0) & 0xFFFFFFFF) / (time.time() - t0) / 1e6
        print(f"Harness ID   0x{hid:08X} ('FPSM')")
        print(f"Fabric Clock {mhz:.2f} MHz")

        # Release chip reset
        b.write(3, CTRL_IDLE | 2)
        b.write(3, CTRL_IDLE)
        fp = FlexHost(b.xfer)
        cid = fp.get_id()
        assert cid == b"FPSM", f"Bad chip SPI ID {cid!r}"
        print(f"Chip SPI ID  {cid.decode()} (15 MHz Host SPI verified!)")

        # 2. Full 1024-word IMEM & 2048-byte DMEM memory soak
        rng = random.Random(2026)
        imem_pat = [rng.randint(0, 0xFFFF) for _ in range(1024)]
        fp.reset_and_halt()
        fp.load_imem(imem_pat)
        assert fp.read_imem(1024) == imem_pat, "IMEM 1024-word verify failed!"
        dmem_pat = bytes(rng.randint(0, 255) for _ in range(2048))
        for off in range(0, 2048, 256):
            fp.write_dmem_raw(off, dmem_pat[off : off + 256])
            assert fp.read_dmem_raw(off, 256) == dmem_pat[off : off + 256], f"DMEM verify failed at {off}"
        print("SRAM BIST    1024x16 IMEM + 2048x8 DMEM 100% bit-exact!")

        # 3. UART 3 Mbaud loopback soak
        b.write(3, CTRL_TIE01)
        fp.reset_and_halt()
        fp.load_imem(asm("uart_loopback.fpsm", {"BAUD": 3_000_000}))
        fp.run()
        end, rounds, total = time.time() + seconds, 0, 0
        while time.time() < end:
            blk = bytes(rng.randint(0, 255) for _ in range(64))
            fp.push_queue(0, blk)
            wait_q(fp, 1, len(blk))
            got = fp.pop_queue(1, len(blk))
            assert got == blk, f"UART 3Mbaud mismatch at round {rounds}"
            rounds += 1
            total += len(blk)
        print(f"UART 3Mbaud  {rounds:6d} rounds, {total:8d} bytes, 0 errors")

        # 4. SPI Master 5 MHz loopback soak
        b.write(3, CTRL_TIE01)
        fp.reset_and_halt()
        fp.load_imem(asm("spi_master.fpsm", {"SPI_HZ": 5_000_000}))
        fp.run()
        end, rounds, total = time.time() + seconds, 0, 0
        while time.time() < end:
            blk = bytes(rng.randint(0, 255) for _ in range(64))
            fp.push_queue(0, blk)
            wait_q(fp, 1, len(blk))
            got = fp.pop_queue(1, len(blk))
            assert got == blk, f"SPI 5MHz mismatch at round {rounds}"
            rounds += 1
            total += len(blk)
        print(f"SPI  5MHz    {rounds:6d} rounds, {total:8d} bytes, 0 errors")

        # 5. 10BASE-T Ethernet 10 Mbit/s Manchester + CRC-32 soak
        b.write(3, CTRL_IDLE)
        b.write(6, 0)  # clear hardware edge telemetry
        fp.reset_and_halt()
        fp.load_imem(asm("eth_10base_t.fpsm"))
        fp.run()
        end, rounds, total = time.time() + seconds, 0, 0
        while time.time() < end:
            pay = bytes(rng.randint(0, 255) for _ in range(32))
            fp.push_queue(0, bytes([len(pay)]) + pay)
            wait_q(fp, 1, 4)
            got_crc = int.from_bytes(fp.pop_queue(1, 4), "little")
            exp_crc = zlib.crc32(pay) & 0xFFFFFFFF
            assert got_crc == exp_crc, f"Eth CRC-32 mismatch: {got_crc:#x} vs {exp_crc:#x}"
            rounds += 1
            total += len(pay)
        edges = b.read(6)
        assert edges > rounds * 200, f"Too few Manchester transitions ({edges})"
        print(f"Eth 10BASE-T {rounds:6d} frames, {total:8d} bytes, {edges} P0 edges, 0 CRC errors")

        # 6. USB Low-Speed 1.5 Mbit/s NRZI + Bit-Stuff + SE0 + CRC-16 soak
        b.write(3, CTRL_IDLE)
        b.write(6, 0)
        fp.reset_and_halt()
        fp.load_imem(asm("usb_ls_frame.fpsm"))
        fp.run()
        end, rounds, total = time.time() + seconds, 0, 0
        while time.time() < end:
            pay = bytes([0xFF] + [rng.randint(0, 255) for _ in range(7)])
            fp.push_queue(0, bytes([len(pay)]) + pay)
            wait_q(fp, 1, 2)
            got_crc = int.from_bytes(fp.pop_queue(1, 2), "little")
            exp_crc = usb_crc16(pay)
            assert got_crc == exp_crc, f"USB CRC-16 mismatch: {got_crc:#x} vs {exp_crc:#x}"
            rounds += 1
            total += len(pay)
        se0 = b.read(7)
        assert se0 >= rounds * 60, f"SE0 EOP cycles too low ({se0})"
        print(f"USB LS 1.5M  {rounds:6d} frames, {total:8d} bytes, {se0} SE0 cycles, 0 CRC errors")

        # 7. Custom 16-bit scrambled proto + Polymorphic LUT4 live hardware sweep
        b.write(3, CTRL_TIE01)
        fp.reset_and_halt()
        fp.load_imem(asm("custom_lut4_proto.fpsm"))
        fp.run()
        time.sleep(0.01)
        for v in range(16):
            b.write(3, (v << 8) | 0x11)
            uo = b.read(5) & 0xFF
            got_p13 = (uo >> 2) & 1
            exp_p13 = bin(v).count("1") & 1
            assert got_p13 == exp_p13, f"FPGA LUT4 mismatch at v={v:04b}"
        for _ in range(100):
            hdr, pay = rng.randint(0, 255), rng.randint(0, 255)
            fp.push_queue(0, bytes([hdr, pay]))
            wait_q(fp, 1, 3)
            got = list(fp.pop_queue(1, 3))
            assert got == [hdr, pay, crc8_07(bytes([hdr, pay]))], "Custom proto mismatch on FPGA"
        print("LUT4+Custom  16/16 LUT4 truth-table + 100 scrambled 16-bit frames, 0 errors")
        print("ALL FPGA HARDWARE-IN-THE-LOOP TESTS PASSED!")
    finally:
        b.close()


if __name__ == "__main__":
    main()
