#!/usr/bin/env python3
"""Build and simulate every program in tests/, and check its expectations.

Assembly programs are tests/*.s; Lisp programs are tests/lisp/*.lisp and go
through tools/lispc.py first. Each test declares what it expects in comments:

    ; param: AW=6               build the hardware with this parameter
    ; expect: halt              ran to HALT without trapping
    ; expect: trap oom          trapped with this cause (type|oom|illegal|jump)
    ; expect: r1 fixnum 55      register r1 holds this fixnum
    ; expect: gc >= 3           any RESULT field, compared with == >= <=
    ; expect-value: (1 2 3)     r1 printed as a Lisp value

A test that does not set CACHE itself is first run with the ideal one-cycle
heap (CACHE=0), where its expectations are checked. It is then run again
with each cache configuration in CACHE_CONFIGS, and everything except the
cycle counts has to come out the same: the caches may only change timing.
A test that sets CACHE is run once, exactly as declared.
"""
import glob
import os
import re
import subprocess
import sys

ROOT = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
BUILD = os.path.join(ROOT, "build")
sys.path.insert(0, os.path.join(ROOT, "tools"))
import asm    # noqa: E402
import lispc  # noqa: E402
import lispi  # noqa: E402

CAUSES = {"type": 1, "oom": 2, "illegal": 3, "jump": 4}
CAUSE_NAMES = {v: k for k, v in CAUSES.items()}
RTL = sorted(glob.glob(os.path.join(ROOT, "rtl", "*.v")))

# Cache configurations every ordinary test is repeated with. The small ones
# have far fewer lines than even a 64-word heap, so lines are evicted through
# all three levels constantly.
CACHE_CONFIGS = [
    ("as shipped", {"CACHE": 1}),
    ("tiny", {"CACHE": 1, "LINE_WORDS": 2, "L1_SETS": 2, "L2_SETS": 2,
              "L3_SETS": 4, "L2_LAT": 1, "L3_LAT": 1, "MEM_LAT": 2}),
    ("direct-mapped", {"CACHE": 1, "LINE_WORDS": 4, "PF_DIST": 1,
                       "L1_SETS": 2, "L1_WAYS": 1, "L2_SETS": 4, "L2_WAYS": 1,
                       "L3_SETS": 8, "L3_WAYS": 1,
                       "L2_LAT": 1, "L3_LAT": 2, "MEM_LAT": 3}),
    ("4-way, no prefetch", {"CACHE": 1, "PREFETCH": 0, "LINE_WORDS": 16,
                            "L1_SETS": 2, "L1_WAYS": 4, "L2_SETS": 2,
                            "L2_WAYS": 4, "L3_SETS": 4, "L3_WAYS": 4,
                            "L2_LAT": 1, "L3_LAT": 1, "MEM_LAT": 2}),
]
# What a cache configuration must leave unchanged.
SAME_KEYS = ["halted", "trapped", "cause", "r1_tag", "r1_val", "r2_tag",
             "r2_val", "gc", "copied", "instrs", "r1_cells", "r1_adj",
             "r2_cells", "r2_adj"]
CACHED_MAX_CYCLES = 20000000
SIM_TIMEOUT = 600   # seconds of wall time for one simulation


def parse_header(text):
    params, checks, value = {}, [], None
    for line in text.splitlines():
        m = re.match(r"\s*;+\s*param:\s*(\w+)\s*=\s*(\d+)", line)
        if m:
            params[m.group(1)] = int(m.group(2))
            continue
        m = re.match(r"\s*;+\s*expect-value:\s*(.+?)\s*$", line)
        if m:
            value = m.group(1)
            checks += [("halted", "==", 1), ("trapped", "==", 0)]
            continue
        m = re.match(r"\s*;+\s*expect:\s*(.+?)\s*$", line)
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
    return params, checks, value


def build_sim(params):
    os.makedirs(BUILD, exist_ok=True)
    key = "_".join("%s%d" % kv for kv in sorted(params.items())) or "default"
    out = os.path.join(BUILD, "tb_%s.vvp" % key)
    srcs = [os.path.join(ROOT, "tb", "tb.v")] + RTL
    if (not os.path.exists(out)
            or any(os.path.getmtime(s) > os.path.getmtime(out) for s in srcs)):
        cmd = ["iverilog", "-g2012", "-I", os.path.join(ROOT, "rtl"), "-o", out]
        for k, v in sorted(params.items()):
            cmd += ["-P", "tb.%s=%d" % (k, v)]
        subprocess.run(cmd + srcs, check=True)
    return out


def simulate(path, params, name=None, max_cycles=None):
    """Build and run one program. Returns (result fields, printed value)."""
    os.makedirs(BUILD, exist_ok=True)
    name = name or os.path.splitext(os.path.basename(path))[0]
    with open(path) as f:
        text = f.read()
    symbols = {}
    if path.endswith(".lisp"):
        text, symbols = lispc.compile_text(text, os.path.relpath(path, ROOT))
        with open(os.path.join(BUILD, name + ".s"), "w") as f:
            f.write(text)
    hexfile = os.path.join(BUILD, name + ".hex")
    with open(hexfile, "w") as f:
        for w in asm.assemble(text):
            f.write("%08x\n" % w)
    cmd = ["vvp", "-n", build_sim(params), "+hex=" + hexfile]
    if max_cycles:
        cmd.append("+max=%d" % max_cycles)
    try:
        out = subprocess.run(cmd, stdout=subprocess.PIPE, stderr=subprocess.STDOUT,
                             universal_newlines=True, timeout=SIM_TIMEOUT).stdout
    except subprocess.TimeoutExpired:
        raise RuntimeError("simulation did not finish in %d seconds" % SIM_TIMEOUT)
    m = re.search(r"^RESULT (.*)$", out, re.M)
    if not m:
        raise RuntimeError("simulation produced no RESULT line:\n" + out[-2000:])
    res = {"undefined": 0}
    for k, v in (kv.split("=") for kv in m.group(1).split()):
        try:
            res[k] = int(v)
        except ValueError:          # an x or z reached the result
            res[k] = -1
            res["undefined"] += 1
    names = {v: k for k, v in symbols.items()}
    value = re.search(r"^VALUE (.*)$", out, re.M).group(1)
    value = re.sub(r"#s(\d+)", lambda g: names.get(int(g.group(1)), g.group(0)), value)
    return res, value


def run_one(path):
    rel = os.path.relpath(path, os.path.join(ROOT, "tests"))
    shown = os.path.splitext(rel)[0]
    with open(path) as f:
        params, checks, want_value = parse_header(f.read())
    pinned = "CACHE" in params
    name = shown.replace(os.sep, "_")
    try:
        res, value = simulate(path, params if pinned else dict(params, CACHE=0),
                              name, CACHED_MAX_CYCLES if pinned else None)
    except (RuntimeError, asm.AsmError, lispc.CompileError) as e:
        return shown, False, [str(e)], {}
    problems = []
    if res["timeout"]:
        problems.append("timed out")
    if res["undefined"]:
        problems.append("the result contains undefined (x) values")
    if res["inv_fail"]:
        problems.append("heap invariant violated %d time(s)" % res["inv_fail"])
    if not checks:
        problems.append("test declares no expectations")
    for key, op, want in checks:
        got = res[key]
        ok = {"==": got == want, ">=": got >= want, "<=": got <= want}[op]
        if not ok:
            problems.append("%s: wanted %s %d, got %d" % (key, op, want, got))
    if want_value is not None and value != want_value:
        problems.append("value: wanted %s, got %s" % (want_value, value))
    if path.endswith(".lisp") and res["halted"]:
        # Independent check: the reference interpreter must agree.
        with open(path) as f:
            ref = lispi.evaluate(f.read())
        if ref != value:
            problems.append("interpreter disagrees: it says %s, hardware says %s"
                            % (ref, value))
    for label, cfg in ([] if pinned else CACHE_CONFIGS):
        where = "with caches (%s)" % label
        try:
            res2, value2 = simulate(path, dict(params, **cfg), name, CACHED_MAX_CYCLES)
        except RuntimeError as e:
            problems.append("%s: %s" % (where, e))
            continue
        if label == "as shipped":
            res["cached_cycles"] = res2["cycles"]
        if res2["undefined"]:
            problems.append("%s: the result contains undefined (x) values" % where)
        if res2["timeout"]:
            problems.append("%s: timed out" % where)
        if res2["inv_fail"]:
            problems.append("%s: heap invariant violated %d time(s)"
                            % (where, res2["inv_fail"]))
        for key in SAME_KEYS:
            if res2[key] != res[key]:
                problems.append("%s: %s is %d, but %d without caches"
                                % (where, key, res2[key], res[key]))
        if value2 != value:
            problems.append("%s: value is %s, but %s without caches"
                            % (where, value2, value))
    return shown, not problems, problems, res


def main():
    tests = sorted(glob.glob(os.path.join(ROOT, "tests", "*.s")))
    tests += sorted(glob.glob(os.path.join(ROOT, "tests", "lisp", "*.lisp")))
    failed = 0
    print("%-20s %-5s %8s %8s %5s %9s %9s" % (
        "test", "", "cycles", "instrs", "gcs", "gc cycles", "cached"))
    for path in tests:
        name, ok, problems, res = run_one(path)
        print("%-20s %-5s %8s %8s %5s %9s %9s" % (
            name, "PASS" if ok else "FAIL", res.get("cycles", "-"),
            res.get("instrs", "-"), res.get("gc", "-"), res.get("gc_cycles", "-"),
            res.get("cached_cycles", "-")))
        for p in problems:
            print("    " + p)
        failed += not ok
    print("\n'cycles' is with the ideal one-cycle heap, 'cached' with the caches as "
          "shipped;\na test that sets CACHE itself shows only its own configuration.")
    print("%d of %d tests passed" % (len(tests) - failed, len(tests)))
    sys.exit(1 if failed else 0)


if __name__ == "__main__":
    main()
