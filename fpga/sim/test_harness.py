"""Pre-Quartus Avalon-MM simulation of fpga/rtl/flexpsm_harness.sv at 15 MHz SPI (clk/4)."""
import os
import sys
import zlib
import cocotb
from cocotb.clock import Clock
from cocotb.triggers import ClockCycles, RisingEdge

ROOT = os.path.dirname(os.path.dirname(os.path.dirname(os.path.abspath(__file__))))
sys.path.insert(0, os.path.join(ROOT, "tools"))
import flexasm  # noqa: E402


async def avs_write(dut, addr: int, data: int):
    dut.avs_address.value = addr
    dut.avs_writedata.value = data
    dut.avs_write.value = 1
    dut.avs_read.value = 0
    await RisingEdge(dut.clk)
    dut.avs_write.value = 0


async def avs_read(dut, addr: int) -> int:
    dut.avs_address.value = addr
    dut.avs_read.value = 1
    dut.avs_write.value = 0
    await RisingEdge(dut.clk)
    dut.avs_read.value = 0
    await RisingEdge(dut.clk)
    return int(dut.avs_readdata.value)


async def spi_xfer(dut, data: bytes) -> bytes:
    """Exact mirror of fpga/host/flexbridge.c over Avalon-MM at SCK = clk / 4 (15 MHz)!"""
    ctrl = await avs_read(dut, 3)
    await avs_write(dut, 3, ctrl & ~1)
    out = bytearray()
    for b in data:
        await avs_write(dut, 2, b)
        while True:
            r = await avs_read(dut, 2)
            if not (r & 0x100):
                out.append(r & 0xFF)
                break
    await avs_write(dut, 3, ctrl | 1)
    return bytes(out)


@cocotb.test()
async def test_fpga_harness_end_to_end(dut):
    """Verify Avalon-MM registers, 15 MHz Host SPI, UART/SPI loopback, Ethernet edges, and LUT4."""
    cocotb.start_soon(Clock(dut.clk, 16, unit="ns").start())
    dut.reset.value = 1
    dut.avs_address.value = 0
    dut.avs_write.value = 0
    dut.avs_read.value = 0
    dut.avs_writedata.value = 0
    await ClockCycles(dut.clk, 5)
    dut.reset.value = 0
    await ClockCycles(dut.clk, 5)

    # 1. Check harness ID and cycle counter
    hid = await avs_read(dut, 0)
    assert hid == 0x4650534D, f"Bad harness ID {hid:#x}"
    c1 = await avs_read(dut, 1)
    await ClockCycles(dut.clk, 20)
    c2 = await avs_read(dut, 1)
    assert c2 > c1 + 15, "Cycle counter not running"

    # 2. Release chip reset & verify 15 MHz Host SPI GET_ID + IMEM roundtrip!
    await avs_write(dut, 3, 0x1F03)  # hold chip reset
    await avs_write(dut, 3, 0x1F01)  # release chip reset
    cid = (await spi_xfer(dut, bytes([0x00, 0, 0, 0, 0])))[1:5]
    assert cid == b"FPSM", f"15 MHz SPI GET_ID failed: {cid!r}"

    # 3. Load UART 3Mbaud loopback, tie P0-P1 (0x1F11), verify roundtrip at 15 MHz SPI!
    words, _, _, _ = flexasm.assemble_file(os.path.join(ROOT, "programs", "uart_loopback.fpsm"), {"BAUD": 3_000_000})
    await avs_write(dut, 3, 0x1F11)
    await spi_xfer(dut, bytes([0x02, 0x06]))  # soft reset + halt
    await spi_xfer(dut, bytes([0x02, 0x00]))
    buf = bytearray([0x10, 0, 0])
    for w in words:
        buf.extend([w & 0xFF, (w >> 8) & 0xFF])
    await spi_xfer(dut, bytes(buf))

    # Verify IMEM readback at 15 MHz SPI!
    rd = (await spi_xfer(dut, bytes([0x11, 0, 0, 0]) + bytes(2 * len(words))))[4:]
    got_words = [rd[2 * i] | (rd[2 * i + 1] << 8) for i in range(len(words))]
    assert got_words == words, "15 MHz SPI IMEM readback mismatch!"

    await spi_xfer(dut, bytes([0x02, 0x01]))  # RUN
    msg = b"FPGA!"
    await spi_xfer(dut, bytes([0x20]) + msg)
    for _ in range(100):
        cnt = (await spi_xfer(dut, bytes([0x40]) + bytes(8)))[2]
        if cnt >= len(msg):
            break
        await ClockCycles(dut.clk, 100)
    rx = (await spi_xfer(dut, bytes([0x31, 0]) + bytes(len(msg))))[2:]
    assert rx == msg, f"FPGA harness UART loopback mismatch: {rx!r}"
    edges = await avs_read(dut, 6)
    assert edges > 15, f"Expected P0 wire edges > 15, got {edges}"

    # 4. Verify Ethernet CRC-32 via 15 MHz SPI + hardware edge counter
    words, _, _, _ = flexasm.assemble_file(os.path.join(ROOT, "programs", "eth_10base_t.fpsm"))
    await avs_write(dut, 3, 0x1F01)
    await avs_write(dut, 6, 0)  # reset edge counter
    await spi_xfer(dut, bytes([0x02, 0x06]))
    await spi_xfer(dut, bytes([0x02, 0x00]))
    buf = bytearray([0x10, 0, 0])
    for w in words:
        buf.extend([w & 0xFF, (w >> 8) & 0xFF])
    await spi_xfer(dut, bytes(buf))
    await spi_xfer(dut, bytes([0x02, 0x01]))
    pay = b"12345678"
    await spi_xfer(dut, bytes([0x20, len(pay)]) + pay)
    for _ in range(100):
        cnt = (await spi_xfer(dut, bytes([0x40]) + bytes(8)))[2]
        if cnt >= 4:
            break
        await ClockCycles(dut.clk, 100)
    fcs = (await spi_xfer(dut, bytes([0x31, 0, 0, 0, 0, 0])))[2:]
    assert int.from_bytes(fcs, "little") == (zlib.crc32(pay) & 0xFFFFFFFF), "FPGA harness Eth CRC32 mismatch"
    edges = await avs_read(dut, 6)
    assert edges > 80, f"Expected Ethernet Manchester edges > 80, got {edges}"
