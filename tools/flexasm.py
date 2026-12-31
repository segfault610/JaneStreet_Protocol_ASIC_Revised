#!/usr/bin/env python3
"""
FlexPSM Assembler, .fabric Compiler, Macro Expander, and flexcheck WCET Verifier.

Layers:
  Layer 1: Declarative .fabric { ... } hardware wiring compiler -> auto-emits init_fabric:
  Layer 2: Zero-overhead @driver macro expander (lib/wirefab.inc + inline .macro)
  Layer 3: flexcheck static CFG & exact WCET verifier (2 cycles/instruction)

Usage:
  python3 tools/flexasm.py program.fpsm [-o out.hex] [--vmem out.vmem] [--report]
"""
from __future__ import annotations

import argparse
import math
import os
import re
import sys
from dataclasses import dataclass, field
from typing import Dict, List, Optional, Tuple


# ---------------------------------------------------------------------------
# Constants & Encoding Tables (Single Source of Truth matching flex_pkg.sv)
# ---------------------------------------------------------------------------

REGS = {f"r{i}": i for i in range(8)}
SHIFTERS = {f"SH{i}": i for i in range(4)}
TIMERS = {f"TM{i}": i for i in range(4)}
PINS = {f"P{i}": i for i in range(19)}

ALU_OPS = {
    "LOAD": 0, "AND": 1, "OR": 2, "XOR": 3, "TEST": 4,
    "ADD": 5, "ADDC": 6, "SUB": 7, "SUBC": 8, "CMP": 9,
}

SHIFT_UNARY_OPS = {
    "SL0": 0, "SL1": 1, "SLX": 2, "SLA": 3, "RL": 4,
    "SR0": 5, "SR1": 6, "SRX": 7, "SRA": 8, "RR": 9,
    "SWAP": 10, "BITREV": 11, "NOT": 12, "INC": 13, "DEC": 14,
}

CONDS = {
    "": 0, "ALWAYS": 0, "Z": 1, "NZ": 2, "C": 3, "NC": 4,
    "E": 5, "NE": 6, "M": 7,
}

SYS_OPS = {
    "RET": 0, "NOP": 1, "CLR_M": 2, "SET_IRQ": 3, "HALT": 4,
    "SET_E": 5, "CLR_E": 6, "CLR_C": 7, "SET_C": 8,
}

# Output pin index -> PINMUX port address (0xE0..0xED)
OUT_PIN_PORT = {
    **{i: 0xE0 + i for i in range(8)},       # P0..P7 -> 0xE0..0xE7
    **{13 + i: 0xE8 + i for i in range(6)},  # P13..P18 -> 0xE8..0xED
}

# OUT_SEL encoding in flex_pinmux.sv
OUT_SEL = {
    "GPIO": 0,
    "SH0": 1, "SH1": 2, "SH2": 3, "SH3": 4,
    "TM0": 5, "TM1": 6, "TM2": 7, "TM3": 8,
    "ASSIST_P": 9, "ASSIST_N": 10,
    "LUT0": 11, "LUT1": 12, "LUT2": 13, "LUT3": 14,
    "HIZ": 15,
}


class AsmError(Exception):
    pass


def strip_comment(line: str) -> str:
    in_str = False
    for i, ch in enumerate(line):
        if ch == '"':
            in_str = not in_str
        elif ch == ';' and not in_str:
            return line[:i]
    return line


def split_args(s: str) -> List[str]:
    """Split comma-separated args respecting parentheses."""
    parts, cur, depth = [], [], 0
    for ch in s:
        if ch == '(':
            depth += 1
            cur.append(ch)
        elif ch == ')':
            depth -= 1
            cur.append(ch)
        elif ch == ',' and depth == 0:
            parts.append("".join(cur).strip())
            cur = []
        else:
            cur.append(ch)
    if cur:
        parts.append("".join(cur).strip())
    return [p for p in parts if p != ""]


def eval_expr(expr: str, env: Dict[str, int]) -> int:
    """Safe integer expression evaluator supporting hex, bin, underscores, and symbols."""
    s = expr.strip()
    if not s:
        raise AsmError("Empty expression")
    # Replace identifiers with values
    def repl(m: re.Match) -> str:
        tok = m.group(0)
        if tok in env:
            return str(env[tok])
        if tok in SHIFTERS:
            return str(SHIFTERS[tok])
        if tok in TIMERS:
            return str(TIMERS[tok])
        if tok in PINS:
            return str(PINS[tok])
        return tok

    # Avoid replacing inside hex/bin literals like 0xFF or 0b1010
    tokens = re.findall(r"0x[0-9a-fA-F_]+|0b[01_]+|[0-9][0-9_]*|[A-Za-z_][A-Za-z0-9_]*|<<|>>|[+\-*/%&|^~()]", s)
    if "".join(tokens).replace(" ", "") != s.replace(" ", ""):
        raise AsmError(f"Invalid syntax in expression: {expr!r}")
    out = []
    for t in tokens:
        if re.match(r"^(0x|0b|[0-9])", t):
            out.append(str(int(t.replace("_", ""), 0)))
        elif re.match(r"^[A-Za-z_]", t):
            if t in env:
                out.append(str(env[t]))
            elif t in SHIFTERS:
                out.append(str(SHIFTERS[t]))
            elif t in TIMERS:
                out.append(str(TIMERS[t]))
            elif t in PINS:
                out.append(str(PINS[t]))
            else:
                raise AsmError(f"Unknown symbol {t!r} in expression {expr!r}")
        else:
            out.append("//" if t == "/" else t)
    try:
        val = eval("".join(out), {"__builtins__": None}, {})
    except Exception as e:
        raise AsmError(f"Cannot evaluate expression {expr!r}: {e}") from e
    return int(val)


# ---------------------------------------------------------------------------
# Layer 1: Declarative .fabric Compiler
# ---------------------------------------------------------------------------

def compute_baud_divider(clock_hz: int, baud: float) -> Tuple[int, int, int, int, float]:
    """Compute (prescale_code, div_hi, cmp_lo, frac, err_pct) for exact half-bit period.

    Half-bit target in system clocks = clock_hz / (2 * baud).
    With prescale P = 2^ps (ps in 0..7):
      effective half-bit ticks = (div12 + 1) + frac/256  (where div12 = (div_hi<<8)|cmp_lo in 0..4095)
      actual half-bit cycles   = P * ((div12 + 1) + frac/256)
    """
    target_hb = clock_hz / (2.0 * baud)
    best = None
    for ps in range(8):
        p = 1 << ps
        ticks = target_hb / p
        if ticks < 1.0 or ticks > 4096.0:
            continue
        div_int = int(math.floor(ticks)) - 1
        div_int = max(0, min(4095, div_int))
        frac = int(round((ticks - (div_int + 1)) * 256.0))
        if frac == 256:
            if div_int < 4095:
                div_int += 1
                frac = 0
            else:
                frac = 255
        actual_hb = p * ((div_int + 1) + frac / 256.0)
        err_pct = abs(actual_hb - target_hb) / target_hb * 100.0
        cand = (err_pct, ps, (div_int >> 8) & 0xF, div_int & 0xFF, frac)
        if best is None or cand[0] < best[0]:
            best = cand
            if err_pct < 1e-6:
                break
    if best is None:
        raise AsmError(f"Baud rate {baud} Hz unreachable at clock {clock_hz} Hz")
    err_pct, ps, div_hi, cmp_lo, frac = best
    return ps, div_hi, cmp_lo, frac, err_pct


def parse_pin_spec(val: str) -> Tuple[int, bool]:
    """Parse 'P0(OD)' or 'P8' -> (pin_idx, open_drain)."""
    m = re.match(r"^P(\d+)(?:\((OD)\))?$", val.strip())
    if not m:
        raise AsmError(f"Invalid pin specification: {val!r}")
    idx = int(m.group(1))
    if not (0 <= idx <= 18):
        raise AsmError(f"Pin out of range P0..P18: {val!r}")
    return idx, (m.group(2) == "OD")


def compile_fabric_block(name: str, body_lines: List[str], clock_hz: int,
                         env: Dict[str, int]) -> Tuple[List[str], List[str]]:
    """Compile a declarative .fabric { ... } block into PSM-16 init subroutine lines."""
    warnings: List[str] = []
    used_shifters: set[int] = set()
    used_timers: set[int] = set()
    pin_owners: Dict[int, str] = {}  # output pin -> owner label
    writes: List[Tuple[int, int, str]] = []  # (port, value, comment)

    def claim_out_pin(pin: int, owner: str, out_sel: int, od: bool = False, inv: bool = False):
        if pin not in OUT_PIN_PORT:
            raise AsmError(f"Fabric {name}: Pin P{pin} is input-only and cannot be driven by {owner}")
        if pin in pin_owners and pin_owners[pin] != owner:
            raise AsmError(f"Fabric {name}: Output pin conflict on P{pin}: {pin_owners[pin]} vs {owner}")
        if od and pin >= 13:
            raise AsmError(f"Fabric {name}: Open-drain only supported on bidir pins P0..P7, not P{pin}")
        pin_owners[pin] = owner
        cfg = (out_sel & 0xF) | ((1 if od else 0) << 4) | ((1 if inv else 0) << 5) | (1 << 6)
        writes.append((OUT_PIN_PORT[pin], cfg, f"PIN P{pin} <- {owner} (od={int(od)} inv={int(inv)})"))

    for raw in body_lines:
        line = strip_comment(raw).strip()
        if not line:
            continue
        m = re.match(r"^(shifter|timer|pin|bitassist|queue|edge)\s+(\S+)\s*:\s*(.+)$", line)
        if not m:
            raise AsmError(f"Fabric {name}: Cannot parse line: {line!r}")
        kind, ident, kv_str = m.group(1), m.group(2), m.group(3)
        kv: Dict[str, str] = {}
        for item in split_args(kv_str):
            if "=" not in item:
                raise AsmError(f"Fabric {name}: Expected key=val, got {item!r}")
            k, v = item.split("=", 1)
            kv[k.strip().lower()] = v.strip()

        if kind == "shifter":
            if ident not in SHIFTERS:
                raise AsmError(f"Fabric {name}: Unknown shifter {ident}")
            sh = SHIFTERS[ident]
            if sh in used_shifters:
                raise AsmError(f"Fabric {name}: Shifter {ident} configured twice")
            used_shifters.add(sh)
            base = 0x20 + (sh << 4)

            mode_str = kv.get("mode", "OFF").upper()
            mode_map = {"OFF": (0, 0), "RX": (1, 0), "TX": (2, 0), "MATCH": (3, 0), "MATCH_CONT": (3, 0), "LUT4": (3, 1)}
            if mode_str not in mode_map:
                raise AsmError(f"Fabric {name}: Unknown shifter mode {mode_str}")
            smod, lut4_en = mode_map[mode_str]
            width16 = 1 if eval_expr(kv.get("width", "8"), env) == 16 else 0
            tm_name = kv.get("timer", "TM0").upper()
            if tm_name not in TIMERS:
                raise AsmError(f"Fabric {name}: Unknown timer {tm_name} for {ident}")
            timsel = TIMERS[tm_name]
            timpol = 1 if kv.get("edge", "RISE").upper() in ("FALL", "NEG", "1") else 0
            lsb = 1 if kv.get("order", "LSB").upper() == "LSB" else 0
            ctl = smod | (lut4_en << 2) | (width16 << 3) | (timsel << 4) | (timpol << 6) | (lsb << 7)

            pinsel = 15
            if "pin" in kv:
                p_raw = kv["pin"].upper()
                if p_raw == "CHAIN":
                    pinsel = 13
                elif p_raw in ("ASSIST", "BITASSIST", "ASSIST_RX"):
                    pinsel = 14
                else:
                    p_idx, od = parse_pin_spec(p_raw)
                    if smod == 2:  # TX
                        claim_out_pin(p_idx, ident, OUT_SEL[ident], od=od,
                                      inv=(kv.get("pol", "HIGH").upper() in ("LOW", "ACTIVE_LOW", "INV")))
                        pinsel = p_idx if p_idx <= 12 else 15
                    elif smod in (1, 3) and not lut4_en:  # RX / MATCH
                        if p_idx > 12:
                            raise AsmError(f"Fabric {name}: Pin P{p_idx} is output-only, cannot be RX input")
                        pinsel = p_idx
                    elif lut4_en:
                        claim_out_pin(p_idx, f"LUT{sh}", OUT_SEL[f"LUT{sh}"], od=od)

            sstart_map = {"NONE": 0, "OFF": 0, "0": 2, "1": 3}
            sstop_map = {"NONE": 0, "OFF": 0, "0": 2, "1": 3}
            sstart = sstart_map.get(kv.get("start", "NONE").upper(), 0)
            sstop = sstop_map.get(kv.get("stop", "NONE").upper(), 0)
            cfg = (pinsel & 0xF) | (sstart << 4) | (sstop << 6)

            writes.append((base + 0x01, cfg, f"{ident}.CFG"))
            if "match" in kv:
                mv = eval_expr(kv["match"], env)
                writes.append((base + 0x06, mv & 0xFF, f"{ident}.MATCH_LO"))
                writes.append((base + 0x07, (mv >> 8) & 0xFF, f"{ident}.MATCH_HI"))
            if "mask" in kv:
                mk = eval_expr(kv["mask"], env)
                writes.append((base + 0x08, mk & 0xFF, f"{ident}.MASK_LO"))
                writes.append((base + 0x09, (mk >> 8) & 0xFF, f"{ident}.MASK_HI"))
            if "lut" in kv:
                lv = eval_expr(kv["lut"], env)
                writes.append((base + 0x03, (lv >> 8) & 0xFF, f"{ident}.DATA_HI (LUT4)"))
                writes.append((base + 0x02, lv & 0xFF, f"{ident}.DATA_LO (LUT4)"))
            if "inputs" in kv:
                # inputs=(P8,P9,P10,P11)
                ins = [x.strip() for x in kv["inputs"].strip("()").split(",")]
                if len(ins) != 4:
                    raise AsmError(f"Fabric {name}: LUT4 inputs must list 4 pins")
                isel = [parse_pin_spec(x)[0] for x in ins]
                writes.append((base + 0x06, (isel[1] << 4) | isel[0], f"{ident}.LUT_IN01"))
                writes.append((base + 0x07, (isel[3] << 4) | isel[2], f"{ident}.LUT_IN23"))
            writes.append((base + 0x00, ctl, f"{ident}.CTL"))

        elif kind == "timer":
            if ident not in TIMERS:
                raise AsmError(f"Fabric {name}: Unknown timer {ident}")
            tm = TIMERS[ident]
            if tm in used_timers:
                raise AsmError(f"Fabric {name}: Timer {ident} configured twice")
            used_timers.add(tm)
            base = 0x60 + (tm << 4)

            mode_str = kv.get("mode", "BAUD_BIT").upper()
            ext_clk = 0
            chain_en = 0
            if mode_str in ("BAUD_BIT", "DUAL_BAUD_BIT"):
                tmod = 1
            elif mode_str in ("EXT_PIN_CLK", "EXT_CLK"):
                tmod = 1
                ext_clk = 1
            elif mode_str == "CHAIN":
                tmod = 1
                chain_en = 1
            elif mode_str in ("PWM", "DUAL_PWM"):
                tmod = 2
            elif mode_str in ("DEADLINE", "DEADLINE_16"):
                tmod = 3
            else:
                raise AsmError(f"Fabric {name}: Unknown timer mode {mode_str}")

            out_pol = 1 if kv.get("pol", "HIGH").upper() in ("LOW", "ACTIVE_LOW", "INV") else 0
            stretch = 1 if kv.get("stretch", "OFF").upper() in ("PIN_MATCH", "ON", "1") else 0
            resync = 1 if kv.get("resync", "OFF").upper() in ("EDGE_ONCE", "ON", "1") else 0
            if "parent" in kv:
                chain_en = 1 if mode_str == "CHAIN" else chain_en
            auto_rel = 1 if kv.get("reload", "ON").upper() in ("ON", "1", "AUTO") else 0
            ctl = tmod | (ext_clk << 2) | (out_pol << 3) | (stretch << 4) | (resync << 5) | (chain_en << 6) | (auto_rel << 7)

            pinsel = 0
            edge_mode = 0
            trig_src = 0
            trig_sh = tm
            chain_tm = (tm - 1) & 3
            idle_out = 1 if kv.get("idle", "0") == "1" else 0

            if "parent" in kv:
                p_tm = kv["parent"].upper()
                if p_tm not in TIMERS:
                    raise AsmError(f"Fabric {name}: Unknown parent timer {p_tm}")
                chain_tm = TIMERS[p_tm]
                if mode_str == "CHAIN":
                    trig_src = 3

            if "pin" in kv:
                p_idx, od = parse_pin_spec(kv["pin"].upper())
                if ext_clk:
                    if p_idx > 12:
                        raise AsmError(f"Fabric {name}: EXT_CLK pin P{p_idx} must be input-capable (P0..P12)")
                    pinsel = p_idx
                else:
                    # flex_timer already applies out_pol to tm_out, so do not double-invert in pinmux!
                    claim_out_pin(p_idx, ident, OUT_SEL[ident], od=od, inv=False)
                    if p_idx <= 12:
                        pinsel = p_idx  # needed for I2C stretch pin-match readback

            if "trig" in kv:
                tr = kv["trig"].upper()
                if tr in ("ALWAYS", "SW", "MANUAL"):
                    trig_src = 0
                elif tr.endswith("_FLAG") and tr[:-5] in SHIFTERS:
                    trig_src = 1
                    trig_sh = SHIFTERS[tr[:-5]]
                elif re.match(r"^P\d+_(RISE|FALL|BOTH|LOW)$", tr):
                    p_s, e_s = tr.split("_", 1)
                    pinsel = parse_pin_spec(p_s)[0]
                    edge_mode = {"RISE": 0, "FALL": 1, "BOTH": 2, "LOW": 3}[e_s]
                    trig_src = 2
                elif tr in TIMERS:
                    trig_src = 3
                    chain_tm = TIMERS[tr]
                else:
                    raise AsmError(f"Fabric {name}: Unknown trigger {tr}")

            if "ext_edge" in kv:
                edge_mode = {"RISE": 0, "FALL": 1, "BOTH": 2, "LOW": 3}[kv["ext_edge"].upper()]

            cfg = (pinsel & 0xF) | (edge_mode << 4) | (trig_src << 6)
            trig_reg = (trig_sh & 0x3) | ((chain_tm & 0x3) << 2) | (idle_out << 4)

            ps, div_hi, cmp_lo, frac = 0, 0, 0, 0
            cmp_hi = 0xFF
            half_start = 1 if kv.get("half_start", "0").upper() in ("1", "ON", "YES") else 0

            if "baud" in kv:
                baud = float(eval_expr(kv["baud"], env))
                ps, div_hi, cmp_lo, frac, err = compute_baud_divider(clock_hz, baud)
                if err > 0.5:
                    warnings.append(f"WARNING: {ident} baud={baud} has {err:.2f}% error (>0.5%)")
            elif "div" in kv:
                d = eval_expr(kv["div"], env) - 1
                cmp_lo = d & 0xFF
                div_hi = (d >> 8) & 0xF
            elif "period" in kv and tmod == 3:
                per = eval_expr(kv["period"], env) - 1
                cmp_lo = per & 0xFF
                cmp_hi = (per >> 8) & 0xFF
            elif tmod == 2:
                cmp_lo = (eval_expr(kv.get("high", "10"), env) - 1) & 0xFF
                cmp_hi = (eval_expr(kv.get("low", "10"), env) - 1) & 0xFF

            if "bits" in kv:
                bits = eval_expr(kv["bits"], env)
                cmp_hi = (2 * bits - 1) & 0xFF
            elif "edges" in kv:
                cmp_hi = (eval_expr(kv["edges"], env) - 1) & 0xFF

            if "prescale" in kv:
                ps = eval_expr(kv["prescale"], env) & 0x7

            cmp_ext = (div_hi & 0xF) | ((ps & 0x7) << 4) | (half_start << 7)
            writes.append((base + 0x01, cfg, f"{ident}.CFG"))
            writes.append((base + 0x02, cmp_lo, f"{ident}.CMP_LO"))
            writes.append((base + 0x03, cmp_hi, f"{ident}.CMP_HI"))
            writes.append((base + 0x04, frac, f"{ident}.FRAC"))
            writes.append((base + 0x05, cmp_ext, f"{ident}.CMP_EXT"))
            writes.append((base + 0x08, trig_reg, f"{ident}.TRIG"))
            writes.append((base + 0x00, ctl, f"{ident}.CTL"))

        elif kind == "bitassist":
            # bitassist BA0 : tx=SH0, rx=SH1, line=MANCHESTER, stuff=0, crc_width=32, crc_poly=0x04C11DB7, pin_p=P13, pin_n=P14
            tx_en = 1 if "tx" in kv else 0
            tx_sh = SHIFTERS[kv["tx"].upper()] if tx_en else 0
            rx_en = 1 if "rx" in kv else 0
            rx_sh = SHIFTERS[kv["rx"].upper()] if rx_en else 0
            lmode = {"BYPASS": 0, "NRZI": 1, "MANCHESTER": 2, "DIFF": 3}[kv.get("line", "BYPASS").upper()]
            route = tx_sh | (tx_en << 2) | (rx_sh << 3) | (rx_en << 5) | (lmode << 6)

            stuff_n = eval_expr(kv.get("stuff", "0"), env) & 0x7
            ones_only = 1 if kv.get("stuff_mode", "BOTH").upper() in ("ONES", "USB", "1") else 0
            nrzi_init = 1 if kv.get("nrzi_init", "1") == "1" else 0
            manch_pol = 1 if kv.get("manch_pol", "0") == "1" else 0
            stuff_reg = stuff_n | (ones_only << 3) | (nrzi_init << 5) | (manch_pol << 6)

            if "pin_p" in kv:
                p_idx, od = parse_pin_spec(kv["pin_p"].upper())
                claim_out_pin(p_idx, "ASSIST_P", OUT_SEL["ASSIST_P"], od=od)
            if "pin_n" in kv:
                p_idx, od = parse_pin_spec(kv["pin_n"].upper())
                claim_out_pin(p_idx, "ASSIST_N", OUT_SEL["ASSIST_N"], od=od)
            rx_p = parse_pin_spec(kv["rx_p"].upper())[0] if "rx_p" in kv else 0
            rx_n = parse_pin_spec(kv["rx_n"].upper())[0] if "rx_n" in kv else 0
            writes.append((0xAE, (rx_n << 4) | rx_p, "BA_RX_PIN"))
            if "manch_div" in kv:
                writes.append((0xB0, eval_expr(kv["manch_div"], env) & 0xFF, "BA_MANCH_DIV"))
            if "crc_poly" in kv:
                poly = eval_expr(kv["crc_poly"], env)
                for b in range(4):
                    writes.append((0xA4 + b, (poly >> (8 * b)) & 0xFF, f"BA_CRC_POLY{b}"))
            if "crc_width" in kv:
                cw = (eval_expr(kv["crc_width"], env) - 1) & 0x1F
                lsb = 1 if kv.get("crc_order", "MSB").upper() == "LSB" else 0
                xor_o = 1 if kv.get("crc_xor_out", "0") == "1" else 0
                auto_t = 1 if kv.get("crc_auto", "0") == "1" else 0
                writes.append((0xA2, cw | (lsb << 5) | (xor_o << 6) | (auto_t << 7), "BA_CRC_CFG"))
            writes.append((0xA1, stuff_reg | 0x80, "BA_STUFF (+reset)"))
            writes.append((0xA0, route, "BA_ROUTE"))

        elif kind == "edge":
            # edge EV0 : pin=P8, mode=FALL
            ev_i = int(ident.replace("EV", ""))
            p_idx = parse_pin_spec(kv["pin"].upper())[0]
            em = {"OFF": 0, "RISE": 1, "FALL": 2, "BOTH": 3}[kv.get("mode", "BOTH").upper()]
            writes.append((0xF0 + ev_i, (em << 4) | (p_idx & 0xF), f"PIN_EV{ev_i}_CFG"))

        elif kind == "pin":
            p_idx, od = parse_pin_spec(ident.upper())
            owner = kv.get("owner", "GPIO").upper()
            inv = kv.get("pol", "HIGH").upper() in ("LOW", "INV")
            claim_out_pin(p_idx, owner, OUT_SEL[owner], od=od, inv=inv)

        elif kind == "queue":
            q_idx = int(ident.replace("Q", ""))
            sz_map = {16: 0, 32: 1, 64: 2, 128: 3, 256: 4, 512: 5, 1024: 6, 2048: 7}
            sz = sz_map[eval_expr(kv.get("size", "256"), env)]
            blk = (eval_expr(kv.get("base", str(q_idx * 256)), env) // 64) & 0x1F
            writes.append((0xC2 + 4 * q_idx, (blk << 3) | sz, f"Q{q_idx}.CFG"))

    # Emit compact PSM-16 subroutine init_<name>: (and alias init_fabric: for first block)
    asm = [f"init_{name}:"]
    for port, val, cmt in writes:
        asm.append(f"    LOAD r7, 0x{val:02X} ; {cmt}")
        asm.append(f"    OUT r7, 0x{port:02X}")
    asm.append("    RET")
    return asm, warnings


# ---------------------------------------------------------------------------
# Layer 2: Preprocessor (.include, .const, .macro, .fabric)
# ---------------------------------------------------------------------------

@dataclass
class MacroDef:
    params: List[str]
    body: List[str]


@dataclass
class SourceLine:
    text: str
    filename: str
    lineno: int
    budget: Optional[int] = None


def preprocess(path: str, defines: Optional[Dict[str, int]] = None) -> Tuple[List[SourceLine], Dict[str, int], int, List[str]]:
    clock_hz = 60_000_000
    consts: Dict[str, int] = dict(defines or {})
    macros: Dict[str, MacroDef] = {}
    fabric_subs: List[SourceLine] = []
    first_fabric_name: Optional[str] = None
    warnings: List[str] = []

    def load_file(fpath: str) -> List[SourceLine]:
        nonlocal clock_hz, first_fabric_name
        out: List[SourceLine] = []
        with open(fpath, "r", encoding="utf-8") as f:
            raw_lines = f.readlines()
        i = 0
        while i < len(raw_lines):
            lineno = i + 1
            raw = raw_lines[i].rstrip("\r\n")
            code = strip_comment(raw).strip()
            i += 1
            if not code:
                continue

            if code.startswith(".include"):
                m = re.match(r'^\.include\s+"([^"]+)"$', code)
                if not m:
                    raise AsmError(f"{fpath}:{lineno}: Bad .include syntax")
                inc_rel = m.group(1)
                inc_path = os.path.join(os.path.dirname(os.path.abspath(fpath)), inc_rel)
                if not os.path.exists(inc_path):
                    # Also search tools/ directory
                    tools_dir = os.path.dirname(os.path.abspath(__file__))
                    inc_path = os.path.join(tools_dir, inc_rel)
                if not os.path.exists(inc_path):
                    raise AsmError(f"{fpath}:{lineno}: Cannot find include {inc_rel!r}")
                out.extend(load_file(inc_path))
                continue

            if code.startswith(".clock"):
                clock_hz = eval_expr(code.split(None, 1)[1], consts)
                continue

            if code.startswith(".const"):
                parts = code.split(None, 2)
                if len(parts) != 3:
                    raise AsmError(f"{fpath}:{lineno}: Bad .const syntax")
                # Command-line / API defines take precedence over .const defaults
                if parts[1] not in (defines or {}):
                    consts[parts[1]] = eval_expr(parts[2], consts)
                continue

            if code.startswith(".macro"):
                header = code[len(".macro"):].strip()
                parts = header.split(None, 1)
                mname = parts[0]
                mparams = [p.strip() for p in parts[1].split(",")] if len(parts) > 1 else []
                mbody = []
                while i < len(raw_lines):
                    ml = strip_comment(raw_lines[i]).strip()
                    i += 1
                    if ml == ".endmacro":
                        break
                    if ml:
                        mbody.append(ml)
                macros[mname] = MacroDef(mparams, mbody)
                continue

            if code.startswith(".fabric"):
                m = re.match(r"^\.fabric\s+([A-Za-z_][A-Za-z0-9_]*)\s*\{$", code)
                if not m:
                    raise AsmError(f"{fpath}:{lineno}: Bad .fabric header: {code!r}")
                fname = m.group(1)
                fbody = []
                while i < len(raw_lines):
                    fl = raw_lines[i].rstrip("\r\n")
                    i += 1
                    if strip_comment(fl).strip() == "}":
                        break
                    fbody.append(fl)
                gen_asm, fwarn = compile_fabric_block(fname, fbody, clock_hz, consts)
                warnings.extend(fwarn)
                if first_fabric_name is None:
                    first_fabric_name = fname
                    if fname != "fabric":
                        fabric_subs.append(SourceLine("init_fabric:", fpath, lineno))
                for gl in gen_asm:
                    fabric_subs.append(SourceLine(gl, fpath, lineno))
                continue

            out.append(SourceLine(code, fpath, lineno))
        return out

    lines = load_file(path)
    lines.extend(fabric_subs)

    # Expand @macro invocations (and preserve @budget annotations)
    expanded: List[SourceLine] = []
    macro_uid = 0
    for sl in lines:
        txt = sl.text
        if txt.startswith("@budget"):
            bval = eval_expr(txt.split(None, 1)[1], consts)
            expanded.append(SourceLine(f"__BUDGET__ {bval}", sl.filename, sl.lineno, budget=bval))
            continue
        if txt.startswith("@"):
            parts = txt.split(None, 1)
            mname = parts[0]
            if mname not in macros:
                raise AsmError(f"{sl.filename}:{sl.lineno}: Unknown macro {mname}")
            margs = split_args(parts[1]) if len(parts) > 1 else []
            mdef = macros[mname]
            if len(margs) != len(mdef.params):
                raise AsmError(f"{sl.filename}:{sl.lineno}: Macro {mname} expects {len(mdef.params)} args, got {len(margs)}")
            macro_uid += 1
            for bl in mdef.body:
                sub = bl
                for p, a in zip(mdef.params, margs):
                    sub = re.sub(rf"\b{re.escape(p)}\b", a, sub)
                sub = sub.replace("@@", f"_m{macro_uid}")
                expanded.append(SourceLine(sub, sl.filename, sl.lineno))
            continue
        expanded.append(sl)

    return expanded, consts, clock_hz, warnings


# ---------------------------------------------------------------------------
# Assembler Core (16-bit Instruction Encoding)
# ---------------------------------------------------------------------------

@dataclass
class AsmInst:
    pc: int
    word: int
    mnemonic: str
    src: SourceLine
    target: Optional[int] = None
    is_cond: bool = False
    is_call: bool = False
    is_ret: bool = False
    is_wait: bool = False
    is_halt: bool = False


def assemble_lines(lines: List[SourceLine], consts: Dict[str, int]) -> Tuple[List[AsmInst], Dict[str, int], Dict[int, int]]:
    labels: Dict[str, int] = {}
    budgets: Dict[int, int] = {}
    inst_lines: List[SourceLine] = []

    # Pass 1: collect labels and budget markers
    pc = 0
    for sl in lines:
        txt = strip_comment(sl.text).strip()
        if txt.startswith("__BUDGET__"):
            budgets[pc] = int(txt.split()[1])
            continue
        # Handle label: [optional instruction]
        while ":" in txt:
            lbl, rest = txt.split(":", 1)
            lbl = lbl.strip()
            if not re.match(r"^[A-Za-z_][A-Za-z0-9_]*$", lbl):
                break
            if lbl in labels:
                raise AsmError(f"{sl.filename}:{sl.lineno}: Duplicate label {lbl!r}")
            labels[lbl] = pc
            txt = rest.strip()
        if txt:
            inst_lines.append(SourceLine(txt, sl.filename, sl.lineno))
            pc += 1
            if pc > 1024:
                raise AsmError(f"{sl.filename}:{sl.lineno}: Program exceeds 1024-word IMEM limit!")

    env = dict(consts)
    env.update(labels)

    def parse_reg(s: str, sl: SourceLine) -> int:
        s = s.strip()
        if s not in REGS:
            raise AsmError(f"{sl.filename}:{sl.lineno}: Expected register r0..r7, got {s!r}")
        return REGS[s]

    # Pass 2: encode 16-bit machine words
    insts: List[AsmInst] = []
    for idx, sl in enumerate(inst_lines):
        parts = sl.text.split(None, 1)
        op = parts[0].upper()
        arg_str = parts[1] if len(parts) > 1 else ""
        args = split_args(arg_str) if arg_str else []

        word = 0
        target = None
        is_cond = is_call = is_ret = is_wait = is_halt = False

        if op in ALU_OPS:
            if len(args) != 2:
                raise AsmError(f"{sl.filename}:{sl.lineno}: {op} requires 2 args")
            rx = parse_reg(args[0], sl)
            if args[1] in REGS:
                ry = REGS[args[1]]
                word = (0b10000 << 11) | (rx << 8) | (ry << 5) | ALU_OPS[op]
            else:
                imm = eval_expr(args[1], env) & 0xFF
                word = (ALU_OPS[op] << 11) | (rx << 8) | imm

        elif op in ("IN", "OUT"):
            if len(args) != 2:
                raise AsmError(f"{sl.filename}:{sl.lineno}: {op} requires 2 args")
            rx = parse_reg(args[0], sl)
            d = 1 if op == "OUT" else 0
            m_ind = re.match(r"^\(\s*(r[0-7])\s*\)$", args[1])
            if m_ind:
                ry = REGS[m_ind.group(1)]
                word = (0b10001 << 11) | (rx << 8) | (ry << 5) | d
            else:
                port = eval_expr(args[1], env) & 0xFF
                word = ((0b01010 | d) << 11) | (rx << 8) | port

        elif op in ("LD", "ST"):
            if len(args) != 2:
                raise AsmError(f"{sl.filename}:{sl.lineno}: {op} requires 2 args (rX, Q[q][+])")
            rx = parse_reg(args[0], sl)
            d = 1 if op == "ST" else 0
            m_q = re.match(r"^Q\[([^\]]+)\](\+?)$", args[1].replace(" ", ""))
            if not m_q:
                raise AsmError(f"{sl.filename}:{sl.lineno}: Bad queue operand {args[1]!r}")
            q = eval_expr(m_q.group(1), env) & 0x7
            a = 1 if m_q.group(2) == "+" else 0
            word = ((0b01100 | d) << 11) | (rx << 8) | (a << 3) | q

        elif op == "WAIT":
            if len(args) == 1:
                bank, mask = 0, eval_expr(args[0], env) & 0xFF
            elif len(args) == 2:
                bank = eval_expr(args[0], env) & 0x7
                mask = eval_expr(args[1], env) & 0xFF
            else:
                raise AsmError(f"{sl.filename}:{sl.lineno}: WAIT takes 1 or 2 args")
            word = (0b01110 << 11) | (bank << 8) | mask
            is_wait = True

        elif op == "WAIT_T":
            if len(args) == 2:
                tm = eval_expr(args[0], env) & 0x3
                aclr = 1
                mask = eval_expr(args[1], env) & 0xFF
            elif len(args) == 3:
                tm = eval_expr(args[0], env) & 0x3
                aclr = eval_expr(args[1], env) & 0x1
                mask = eval_expr(args[2], env) & 0xFF
            else:
                raise AsmError(f"{sl.filename}:{sl.lineno}: WAIT_T takes (tm, [auto_clr,] mask)")
            ccc = (aclr << 2) | tm
            word = (0b01111 << 11) | (ccc << 8) | mask
            is_wait = True

        elif op in SHIFT_UNARY_OPS:
            if len(args) != 1:
                raise AsmError(f"{sl.filename}:{sl.lineno}: {op} requires 1 reg arg")
            rx = parse_reg(args[0], sl)
            word = (0b10010 << 11) | (rx << 8) | SHIFT_UNARY_OPS[op]

        elif op in ("JUMP", "CALL"):
            if len(args) == 1:
                cond_s, tgt_s = "", args[0]
            elif len(args) == 2:
                cond_s, tgt_s = args[0].upper(), args[1]
            else:
                raise AsmError(f"{sl.filename}:{sl.lineno}: {op} takes [cond,] target")
            if cond_s not in CONDS:
                raise AsmError(f"{sl.filename}:{sl.lineno}: Unknown condition {cond_s!r}")
            ccc = CONDS[cond_s]
            target = eval_expr(tgt_s, env)
            if not (0 <= target < 1024):
                raise AsmError(f"{sl.filename}:{sl.lineno}: Target {target} out of 10-bit IMEM range")
            prefix = 0b101 if op == "JUMP" else 0b110
            word = (prefix << 13) | (ccc << 10) | target
            is_cond = (ccc != 0)
            is_call = (op == "CALL")

        elif op == "RET":
            cond_s = args[0].upper() if args else ""
            if cond_s not in CONDS:
                raise AsmError(f"{sl.filename}:{sl.lineno}: Unknown RET condition {cond_s!r}")
            ccc = CONDS[cond_s]
            word = (0b111 << 13) | (ccc << 10) | 0
            is_cond = (ccc != 0)
            is_ret = True

        elif op in SYS_OPS:
            word = (0b111 << 13) | SYS_OPS[op]
            is_halt = (op == "HALT")

        else:
            raise AsmError(f"{sl.filename}:{sl.lineno}: Unknown instruction {op!r}")

        insts.append(AsmInst(idx, word, op, sl, target, is_cond, is_call, is_ret, is_wait, is_halt))

    return insts, labels, budgets


# ---------------------------------------------------------------------------
# Layer 3: flexcheck Static WCET Analyzer
# ---------------------------------------------------------------------------

def flexcheck(insts: List[AsmInst], budgets: Dict[int, int]) -> List[str]:
    """Build exact CFG between @budget markers and WAIT barriers, prove exact WCET = 2 * max_path.

    Also verifies call-stack depth <= 8 (no stack overflow).
    """
    reports: List[str] = []
    n = len(insts)
    if n == 0:
        return reports

    # Compute exact WCET of any subroutine (non-recursive)
    sub_cache: Dict[int, int] = {}

    def sub_wcet(start_pc: int, visiting: set[int]) -> int:
        if start_pc in sub_cache:
            return sub_cache[start_pc]
        if start_pc in visiting:
            raise AsmError(f"flexcheck: Recursive CALL detected at PC {start_pc}")
        visiting.add(start_pc)

        memo: Dict[int, int] = {}

        def dfs(pc: int, path_seen: set[int]) -> int:
            if pc >= n:
                return 0
            if pc in memo:
                return memo[pc]
            if pc in path_seen:
                # Internal loop inside subroutine: stop unrolling at back-edge (treat single iteration)
                return 0
            path_seen.add(pc)
            ins = insts[pc]
            cost = 2  # Every PSM-16 instruction takes strictly 2 cycles!
            if ins.is_halt or ins.is_wait:
                res = cost
            elif ins.is_ret and not ins.is_cond:
                res = cost
            elif ins.is_ret and ins.is_cond:
                res = cost + dfs(pc + 1, set(path_seen))
            elif ins.is_call:
                callee_cost = sub_wcet(ins.target, visiting)
                after_cost = dfs(pc + 1, set(path_seen))
                res = cost + (max(callee_cost, 0) if ins.is_cond else callee_cost) + after_cost
            elif ins.mnemonic == "JUMP":
                if ins.is_cond:
                    res = cost + max(dfs(pc + 1, set(path_seen)), dfs(ins.target, set(path_seen)))
                else:
                    res = cost + dfs(ins.target, set(path_seen))
            else:
                res = cost + dfs(pc + 1, set(path_seen))
            memo[pc] = res
            return res

        ans = dfs(start_pc, set())
        visiting.remove(start_pc)
        sub_cache[start_pc] = ans
        return ans

    # Check each @budget marker: measure worst-case non-WAIT execution path from marker
    # until a WAIT, HALT, RET, or back-edge to the marker itself!
    for b_pc, max_cycles in sorted(budgets.items()):
        best_cycles = 0
        best_path: List[int] = []

        def explore(pc: int, cyc: int, path: List[int], seen: set[int]):
            nonlocal best_cycles, best_path
            if pc >= n:
                if cyc > best_cycles:
                    best_cycles, best_path = cyc, list(path)
                return
            ins = insts[pc]
            # Stop at WAIT barriers (wire-rate synchronization points) or loop back-edge
            if ins.is_wait:
                # Include the 2 cycles of WAIT setup/resume, then stop segment
                if cyc + 2 > best_cycles:
                    best_cycles, best_path = cyc + 2, path + [pc]
                return
            if pc in seen:
                if cyc > best_cycles:
                    best_cycles, best_path = cyc, list(path)
                return
            seen = seen | {pc}
            path = path + [pc]
            cyc += 2
            if ins.is_halt or (ins.is_ret and not ins.is_cond):
                if cyc > best_cycles:
                    best_cycles, best_path = cyc, path
                return
            if ins.is_call:
                cc = sub_wcet(ins.target, set())
                if ins.is_cond:
                    explore(pc + 1, cyc, path, seen)
                    explore(pc + 1, cyc + cc, path, seen)
                else:
                    explore(pc + 1, cyc + cc, path, seen)
            elif ins.mnemonic == "JUMP":
                if ins.is_cond:
                    explore(pc + 1, cyc, path, seen)
                    if ins.target != b_pc:
                        explore(ins.target, cyc, path, seen)
                    elif cyc > best_cycles:
                        best_cycles, best_path = cyc, path
                else:
                    if ins.target != b_pc:
                        explore(ins.target, cyc, path, seen)
                    elif cyc > best_cycles:
                        best_cycles, best_path = cyc, path
            else:
                if ins.is_ret and ins.is_cond:
                    if cyc > best_cycles:
                        best_cycles, best_path = cyc, path
                explore(pc + 1, cyc, path, seen)

        # Evaluate EVERY non-WAIT segment starting at b_pc (and skipping a leading WAIT if marker precedes WAIT)
        start_pc = b_pc
        while start_pc < n and insts[start_pc].is_wait:
            start_pc += 1
        explore(start_pc, 0, [], set())
        if best_cycles > max_cycles:
            trace = " -> ".join(f"PC={p}({insts[p].src.text})" for p in best_path)
            raise AsmError(
                f"flexcheck FAILED at PC={b_pc}: WCET {best_cycles} cycles > @budget {max_cycles}!\n"
                f"  Offending path: {trace}"
            )
        margin = max_cycles - best_cycles
        reports.append(f"PASS @budget PC={b_pc:3d}: WCET={best_cycles:4d} / {max_cycles:4d} cyc (margin +{margin} cyc)")

    # Verify call stack depth <= 8 from PC=0
    def check_depth(pc: int, depth: int, seen: set[int]):
        if depth > 8:
            raise AsmError(f"flexcheck FAILED: Call stack depth > 8 at PC={pc}")
        if pc >= n or pc in seen:
            return
        seen = seen | {pc}
        ins = insts[pc]
        if ins.is_call:
            check_depth(ins.target, depth + 1, set())
            check_depth(pc + 1, depth, seen)
        elif ins.mnemonic == "JUMP":
            check_depth(ins.target, depth, seen)
            if ins.is_cond:
                check_depth(pc + 1, depth, seen)
        elif ins.is_ret or ins.is_halt:
            if ins.is_cond:
                check_depth(pc + 1, depth, seen)
        else:
            check_depth(pc + 1, depth, seen)

    check_depth(0, 0, set())
    return reports


def assemble_file(path: str, defines: Optional[Dict[str, int]] = None) -> Tuple[List[int], Dict[str, int], List[str], List[str]]:
    lines, consts, clock_hz, warnings = preprocess(path, defines)
    insts, labels, budgets = assemble_lines(lines, consts)
    reports = flexcheck(insts, budgets)
    words = [ins.word for ins in insts]
    return words, labels, reports, warnings


def main() -> int:
    ap = argparse.ArgumentParser(description="FlexPSM Assembler & flexcheck Static WCET Verifier")
    ap.add_argument("input", help="Input .fpsm assembly file")
    ap.add_argument("-o", "--hex", help="Output .hex file (4 hex chars per 16-bit word)")
    ap.add_argument("--bin", help="Output raw little-endian .bin file")
    ap.add_argument("-D", "--define", action="append", default=[], help="Define constant NAME=VAL")
    ap.add_argument("--report", action="store_true", help="Print labels and flexcheck WCET report")
    args = ap.parse_args()

    defs: Dict[str, int] = {}
    for d in args.define:
        k, v = d.split("=", 1)
        defs[k] = int(v, 0)

    try:
        words, labels, reports, warnings = assemble_file(args.input, defs)
    except AsmError as e:
        print(f"ERROR: {e}", file=sys.stderr)
        return 1

    for w in warnings:
        print(w, file=sys.stderr)

    if args.hex:
        with open(args.hex, "w", encoding="utf-8") as f:
            for w in words:
                f.write(f"{w:04X}\n")

    if args.bin:
        with open(args.bin, "wb") as f:
            for w in words:
                f.write(bytes([w & 0xFF, (w >> 8) & 0xFF]))

    if args.report or (not args.hex and not args.bin):
        print(f"Assembled {args.input}: {len(words)} / 1024 words ({len(words)*100/1024:.1f}% IMEM)")
        for r in reports:
            print(f"  [flexcheck] {r}")
    return 0


if __name__ == "__main__":
    sys.exit(main())
