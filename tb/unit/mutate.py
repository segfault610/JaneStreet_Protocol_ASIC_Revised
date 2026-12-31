#!/usr/bin/env python3
"""
Mutation Testing for FlexPSM Verification Suite.

Injects 6 deliberate, realistic RTL defects into temporary copies of FlexPSM
modules and verifies that our differential testbench & formal proofs catch
(kill) 100% of mutants!
"""
import os
import shutil
import subprocess
import sys
import tempfile

ROOT = os.path.dirname(os.path.dirname(os.path.dirname(os.path.abspath(__file__))))
SRC = os.path.join(ROOT, "src")
TB_UNIT = os.path.join(ROOT, "tb", "unit")

MUTANTS = [
    (
        "psm_flip_carry",
        "flex_psm16.sv",
        "arith_cout = arith_sub ? !arith_sum[8] : arith_sum[8];",
        "arith_cout = arith_sum[8]; // MUTANT: drop borrow invert",
        "diff",
    ),
    (
        "psm_drop_call_push",
        "flex_psm16.sv",
        "sp        <= sp + 3'd1;",
        "sp        <= sp; // MUTANT: freeze stack pointer on CALL",
        "diff",
    ),
    (
        "psm_break_zero_flag",
        "flex_psm16.sv",
        "flag_z <= (arith_res == 8'd0);",
        "flag_z <= 1'b0; // MUTANT: stick Z=0 on arithmetic",
        "diff",
    ),
    (
        "psm_break_bitrev",
        "flex_psm16.sv",
        "shift_res   = {op_a[0], op_a[1], op_a[2], op_a[3], op_a[4], op_a[5], op_a[6], op_a[7]};",
        "shift_res   = op_a; // MUTANT: disable BITREV",
        "diff",
    ),
    (
        "pinmux_break_opendrain",
        "flex_pinmux.sv",
        "assign uio_out[b] = od_en ? 1'b0 : val;",
        "assign uio_out[b] = val; // MUTANT: drive strong 1 in open-drain!",
        "formal_pinmux",
    ),
    (
        "bitassist_break_crc",
        "flex_bitassist.sv",
        "fb = st[0] ^ din;",
        "fb = st[0]; // MUTANT: drop data input in reflected CRC",
        "datapath",
    ),
]


def run_mutant(name: str, filename: str, old: str, new: str, suite: str) -> bool:
    tmp = tempfile.mkdtemp(prefix=f"mut_{name}_")
    try:
        # Copy all src files into tmp
        for f in os.listdir(SRC):
            full = os.path.join(SRC, f)
            if os.path.isfile(full):
                shutil.copy2(full, os.path.join(tmp, f))

        target_path = os.path.join(tmp, filename)
        txt = open(target_path, "r", encoding="utf-8").read()
        if old not in txt:
            raise RuntimeError(f"Mutant target string not found in {filename}")
        open(target_path, "w", encoding="utf-8").write(txt.replace(old, new, 1))

        if suite == "diff":
            shutil.copy2(os.path.join(TB_UNIT, "psm_vectors.txt"), os.path.join(tmp, "psm_vectors.txt"))
            shutil.copy2(os.path.join(TB_UNIT, "tb_psm16_diff.sv"), os.path.join(tmp, "tb_psm16_diff.sv"))
            vvp = os.path.join(tmp, "sim.vvp")
            subprocess.run(
                ["iverilog", "-g2012", "-s", "tb_psm16_diff", "-o", vvp,
                 os.path.join(tmp, "flex_pkg.sv"), os.path.join(tmp, "flex_psm16.sv"),
                 os.path.join(tmp, "tb_psm16_diff.sv")],
                check=True, stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL
            )
            res = subprocess.run(["vvp", "-n", vvp], cwd=tmp, capture_output=True, text=True)
            killed = "FAIL" in res.stdout
        elif suite == "datapath":
            shutil.copy2(os.path.join(TB_UNIT, "tb_datapath.sv"), os.path.join(tmp, "tb_datapath.sv"))
            vvp = os.path.join(tmp, "sim.vvp")
            subprocess.run(
                ["iverilog", "-g2012", "-s", "tb_datapath", "-o", vvp,
                 os.path.join(tmp, "flex_pkg.sv"), os.path.join(tmp, "flex_timer.sv"),
                 os.path.join(tmp, "flex_shifter.sv"), os.path.join(tmp, "flex_bitassist.sv"),
                 os.path.join(tmp, "tb_datapath.sv")],
                check=True, stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL
            )
            res = subprocess.run(["vvp", "-n", vvp], cwd=tmp, capture_output=True, text=True)
            killed = "FAIL" in res.stdout
        elif suite == "formal_pinmux":
            sby_cfg = (
                "[options]\nmode prove\ndepth 8\n[engines]\nsmtbmc z3\n"
                "[script]\nread -formal -sv flex_pkg.sv\nread -formal -sv flex_pinmux.sv\nprep -top flex_pinmux\n"
                "[files]\nflex_pkg.sv\nflex_pinmux.sv\n"
            )
            sby_file = os.path.join(tmp, "mut.sby")
            open(sby_file, "w").write(sby_cfg)
            res = subprocess.run(["sby", "-f", sby_file], cwd=tmp, capture_output=True, text=True)
            killed = res.returncode != 0
        else:
            raise ValueError(suite)
        return killed
    finally:
        shutil.rmtree(tmp, ignore_errors=True)


def main() -> int:
    # Ensure differential vectors exist
    vec = os.path.join(TB_UNIT, "psm_vectors.txt")
    if not os.path.exists(vec):
        subprocess.run([sys.executable, os.path.join(TB_UNIT, "gen_psm_vectors.py"), "42", "20"], check=True)

    killed_cnt = 0
    for name, fn, old, new, suite in MUTANTS:
        killed = run_mutant(name, fn, old, new, suite)
        status = "KILLED" if killed else "SURVIVED"
        print(f"  [{status}] {name:24s} ({fn} via {suite})")
        if killed:
            killed_cnt += 1

    print(f"Mutation score: {killed_cnt}/{len(MUTANTS)} ({100.0 * killed_cnt / len(MUTANTS):.1f}%)")
    return 0 if killed_cnt == len(MUTANTS) else 1


if __name__ == "__main__":
    sys.exit(main())
