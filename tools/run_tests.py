#!/usr/bin/env python3
"""Assemble and simulate every program in tests/, and check its expectations.

Each test declares what it expects in comments:

    ; param: AW=6             build the hardware with this parameter
    ; expect: halt            ran to HALT without trapping
    ; expect: trap oom        trapped with this cause (type|oom|illegal|jump)
    ; expect: r1 fixnum 55    register r1 holds this fixnum
    ; expect: gc >= 3         any RESULT field, compared with == >= <=
"""
import glob
import os
import re
import subprocess
import sys

ROOT = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
BUILD = os.path.join(ROOT, "build")
sys.path.insert(0, os.path.join(ROOT, "tools"))
import asm  # noqa: E402

CAUSES = {"type": 1, "oom": 2, "illegal": 3, "jump": 4}
RTL = sorted(glob.glob(os.path.join(ROOT, "rtl", "*.v")))


def parse_header(text):
    params, checks = {}, []
    for line in text.splitlines():
        m = re.match(r"\s*;\s*param:\s*(\w+)\s*=\s*(\d+)", line)
        if m:
            params[m.group(1)] = int(m.group(2))
            continue
        m = re.match(r"\s*;\s*expect:\s*(.+?)\s*$", line)
        if not m:
            continue
        e = m.group(1).split()
        if e == ["halt"]:
            checks += [("halted", "==", 1), ("trapped", "==", 0)]
        elif e[0] == "trap" and len(e) == 2:
            checks += [("trapped", "==", 1), ("cause", "==", CAUSES[e[1]])]
        elif len(e) == 3 and e[1] == "fixnum":
            checks += [(e[0] + "_tag", "==", 0), (e[0] + "_val", "==", int(e[2]))]
        elif len(e) == 3 and e[1] in ("==", ">=", "<="):
            checks.append((e[0], e[1], int(e[2])))
        else:
            raise SystemExit("bad expectation: %s" % line)
    return params, checks


def build_sim(params):
    key = "_".join("%s%d" % kv for kv in sorted(params.items())) or "default"
    out = os.path.join(BUILD, "tb_%s.vvp" % key)
    if not os.path.exists(out):
        cmd = ["iverilog", "-g2012", "-I", os.path.join(ROOT, "rtl"), "-o", out]
        for k, v in sorted(params.items()):
            cmd += ["-P", "tb.%s=%d" % (k, v)]
        cmd += [os.path.join(ROOT, "tb", "tb.v")] + RTL
        subprocess.run(cmd, check=True)
    return out


def run_one(path):
    name = os.path.splitext(os.path.basename(path))[0]
    with open(path) as f:
        text = f.read()
    params, checks = parse_header(text)
    hexfile = os.path.join(BUILD, name + ".hex")
    with open(hexfile, "w") as f:
        for w in asm.assemble(text):
            f.write("%08x\n" % w)
    sim = build_sim(params)
    out = subprocess.run(["vvp", "-n", sim, "+hex=" + hexfile],
                         stdout=subprocess.PIPE, stderr=subprocess.STDOUT,
                         universal_newlines=True).stdout
    m = re.search(r"^RESULT (.*)$", out, re.M)
    if not m:
        return name, False, ["no RESULT line:\n" + out], {}
    res = {k: int(v) for k, v in (kv.split("=") for kv in m.group(1).split())}
    problems = []
    if res["timeout"]:
        problems.append("timed out")
    if res["inv_fail"]:
        problems.append("heap invariant violated %d time(s)" % res["inv_fail"])
    if not checks:
        problems.append("test declares no expectations")
    for key, op, want in checks:
        got = res[key]
        ok = {"==": got == want, ">=": got >= want, "<=": got <= want}[op]
        if not ok:
            problems.append("%s: wanted %s %d, got %d" % (key, op, want, got))
    return name, not problems, problems, res


def main():
    os.makedirs(BUILD, exist_ok=True)
    for old in glob.glob(os.path.join(BUILD, "*.vvp")):
        os.remove(old)
    tests = sorted(glob.glob(os.path.join(ROOT, "tests", "*.s")))
    failed = 0
    print("%-18s %-5s %8s %8s %5s %9s" % ("test", "", "cycles", "instrs", "gcs", "gc cycles"))
    for path in tests:
        name, ok, problems, res = run_one(path)
        print("%-18s %-5s %8s %8s %5s %9s" % (
            name, "PASS" if ok else "FAIL", res.get("cycles", "-"),
            res.get("instrs", "-"), res.get("gc", "-"), res.get("gc_cycles", "-")))
        for p in problems:
            print("    " + p)
        failed += not ok
    print("\n%d of %d tests passed" % (len(tests) - failed, len(tests)))
    sys.exit(1 if failed else 0)


if __name__ == "__main__":
    main()
