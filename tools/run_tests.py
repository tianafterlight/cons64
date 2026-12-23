#!/usr/bin/env python3
"""Build and simulate every program in tests/, and check its expectations.

Assembly programs are tests/*.s; Lisp programs are tests/lisp/*.lisp and go
through tools/lispc.py first. Each test declares what it expects in comments:

    ; param: AW=6               build the hardware with this parameter
    ; expect: halt              ran to HALT without trapping
    ; expect: trap oom          trapped with this cause
                                (type|oom|illegal|jump|prot|priv)
    ; expect: r1 fixnum 55      register r1 holds this fixnum
    ; expect: gc >= 3           any RESULT field, compared with == >= <=
    ; expect-value: (1 2 3)     r1 printed as a Lisp value
    ; expect-out: 7             the next word the kernel sent to the console

Operating-system tests are tests/os/*.os: the kernel in os/kernel.lisp plus
the programs in the file, built into one image by tools/osbuild.py.

A test that does not set CACHE itself is first run with the ideal one-cycle
heap (CACHE=0), where its expectations are checked. It is then run again
with each cache configuration in CACHE_CONFIGS, and everything the program
can observe has to come out the same: the caches may only change timing.
A test that sets CACHE is run once, exactly as declared.

The collector normally works in the background, and how far it has got when
the program does something depends on timing. So each test is also run with
the collector that stops the processor (CONCURRENT=0) and with one that
collects in the background all the time (GC_EAGER=1), and again the program
must not be able to tell. A test that sets CONCURRENT is not varied this way.

With the collector that stops the processor, timing decides nothing, so
there a cache configuration must also leave the number of collections, the
cells copied and the layout of the lists exactly as they were.

Every test is also run on hardware with more processors (CORE_CONFIGS). A
program that starts none of them must not be able to tell they are there.
Under the kernel they are all used, and then timing decides which process
runs when: what each process ends with must stay the same, but not the order
they end in, nor how many instructions it took. The same goes for a test
that sets NCPU itself and starts the other processors by hand. A test whose
answer depends on which process runs first says `; cores: 1` and is left
alone.

Tests run several at a time; CONS64_JOBS sets how many (default: one for
each processor of this computer, at most 8).
"""
import glob
import multiprocessing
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

CAUSES = {"type": 1, "oom": 2, "illegal": 3, "jump": 4, "prot": 5, "priv": 6}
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
# Other ways to run the collector. None may change what a program computes.
GC_CONFIGS = [
    ("collector stops the processor", {"CONCURRENT": 0, "CACHE": 0}),
    ("collecting all the time", {"GC_EAGER": 1, "CACHE": 0}),
    ("collecting all the time, tiny caches",
     dict(CACHE_CONFIGS[1][1], GC_EAGER=1)),
    ("collector stops the processor, tiny caches",
     dict(CACHE_CONFIGS[1][1], CONCURRENT=0)),
]
# More processors. None may change what a program computes either.
CORE_CONFIGS = [
    ("2 processors", {"NCPU": 2, "CACHE": 0}),
    ("4 processors", {"NCPU": 4, "CACHE": 0}),
    ("2 processors, collector stops them", {"NCPU": 2, "CONCURRENT": 0, "CACHE": 0}),
    ("3 processors, collecting all the time, tiny caches",
     dict(CACHE_CONFIGS[1][1], NCPU=3, GC_EAGER=1)),
]
# The last of those is also compared with the first of them, by STW_KEYS.
STW_PAIR = ("collector stops the processor",
            "collector stops the processor, tiny caches")
# What every configuration must leave unchanged: all a program can observe.
# A register that holds a pointer is compared by what it points to, which is
# the printed value, not by the address.
SAME_KEYS = ["halted", "trapped", "cause", "r1_tag", "r2_tag", "instrs",
             "r1_cells", "r2_cells", "kentries", "outs"]
# When several processors run programs, timing decides how many instructions
# it takes and in what order things happen. This much must still hold.
RACE_KEYS = ["halted", "trapped", "cause", "r1_tag", "r2_tag"]
# With the collector that stops the processor, a cache configuration must
# also leave the collections themselves and the heap layout unchanged.
STW_KEYS = ["r1_val", "r2_val", "gc", "copied", "r1_adj", "r2_adj"]
POINTER_TAGS = (1, 5)
CACHED_MAX_CYCLES = 20000000
SIM_TIMEOUT = 600   # seconds of wall time for one simulation
if os.environ.get("CONS64_QUICK"):
    # A faster pass, for trying out a change: one cache configuration
    # instead of four, and less patience with a design that hangs.
    CACHE_CONFIGS = CACHE_CONFIGS[1:2]
    GC_CONFIGS = GC_CONFIGS[:2]
    CORE_CONFIGS = CORE_CONFIGS[1:2]
    CACHED_MAX_CYCLES = 6000000
    SIM_TIMEOUT = 150


def parse_header(text):
    """Returns (params, checks, expected value, expected console lines)."""
    params, checks, value, console = {}, [], None, None
    for line in text.splitlines():
        m = re.match(r"\s*;+\s*param:\s*(\w+)\s*=\s*(\d+)", line)
        if m:
            params[m.group(1)] = int(m.group(2))
            continue
        m = re.match(r"\s*;+\s*expect-out:\s*(.+?)\s*$", line)
        if m:
            console = (console or []) + [m.group(1)]
            continue
        if re.match(r"\s*;+\s*expect-no-out\s*$", line):
            console = console or []
            continue
        m = re.match(r"\s*;+\s*expect-value:\s*(.+?)\s*$", line)
        if m:
            value = m.group(1)
            checks += [("halted", "==", 1), ("trapped", "==", 0)]
            continue
        m = re.match(r"\s*;+\s*expect:\s*(.+?)\s*$", line)
        if not m:
            continue
        e = re.split(r"\s{2,}", m.group(1))[0].split()   # a note may follow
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
    return params, checks, value, console


def build_sim(params):
    os.makedirs(BUILD, exist_ok=True)
    key = "_".join("%s%d" % kv for kv in sorted(params.items())) or "default"
    out = os.path.join(BUILD, "tb_%s.vvp" % key)
    srcs = [os.path.join(ROOT, "tb", "tb.v")] + RTL
    if (not os.path.exists(out)
            or any(os.path.getmtime(s) > os.path.getmtime(out) for s in srcs)):
        # Built under another name and moved into place, so that two runs
        # that want the same simulator at once never see half of one.
        part = "%s.%d.part" % (out, os.getpid())
        cmd = ["iverilog", "-g2012", "-I", os.path.join(ROOT, "rtl"), "-o", part]
        for k, v in sorted(params.items()):
            cmd += ["-P", "tb.%s=%d" % (k, v)]
        subprocess.run(cmd + srcs, check=True)
        os.replace(part, out)
    return out


def simulate(path, params, name=None, max_cycles=None):
    """Build and run one program. Returns (result fields, printed value).

    The result fields also hold "console": the lines the kernel printed.
    """
    os.makedirs(BUILD, exist_ok=True)
    name = name or os.path.splitext(os.path.basename(path))[0]
    with open(path) as f:
        text = f.read()
    symbols = {}
    if path.endswith(".os"):
        import osbuild
        text, symbols = osbuild.build_text(text, os.path.relpath(path, ROOT))
    elif path.endswith(".lisp"):
        text, symbols = lispc.compile_text(text, os.path.relpath(path, ROOT))
    if not path.endswith(".s"):
        with open(os.path.join(BUILD, name + ".s"), "w") as f:
            f.write(text)
    return simulate_asm(text, symbols, params, name, max_cycles)


def simulate_asm(text, symbols, params, name, max_cycles=None):
    """Assemble and run assembly text. Returns what simulate() returns."""
    os.makedirs(BUILD, exist_ok=True)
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

    def named(s):
        return re.sub(r"#s(\d+)", lambda g: names.get(int(g.group(1)), g.group(0)), s)
    res["console"] = [named(s) for s in re.findall(r"^OUT (.*)$", out, re.M)]
    return res, named(re.search(r"^VALUE (.*)$", out, re.M).group(1))


def unordered(value):
    """The items of a printed list, sorted: the same for two lists that
    differ only in order. Anything else comes back as it is."""
    if not (value.startswith("(") and value.endswith(")")):
        return value
    items, depth, word = [], 0, ""
    for ch in value[1:-1]:
        if ch.isspace() and depth == 0:
            if word:
                items.append(word)
            word = ""
            continue
        depth += (ch == "(") - (ch == ")")
        word += ch
    if word:
        items.append(word)
    return sorted(items)


def run_one(path):
    rel = os.path.relpath(path, os.path.join(ROOT, "tests"))
    shown = os.path.splitext(rel)[0]
    with open(path) as f:
        text = f.read()
    params, checks, want_value, want_console = parse_header(text)
    one_core = re.search(r"^\s*;+\s*cores:\s*1\s*$", text, re.M) is not None
    # Does timing decide the order of events in the first run itself?
    racing = params.get("NCPU", 1) > 1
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
    if res["sec_fail"] and not any(c[0] == "sec_fail" for c in checks):
        problems.append("the normal world reached secure memory %d time(s)"
                        % res["sec_fail"])
    if want_console is not None and res["console"] != want_console:
        problems.append("console: wanted %s, got %s" % (want_console, res["console"]))
    if res["undefined"]:
        problems.append("the result contains undefined (x) values")
    if res["inv_fail"]:
        problems.append("heap invariant violated %d time(s)" % res["inv_fail"])
    if res["ts_fail"]:
        problems.append("a register held a pointer into the old space %d time(s)"
                        % res["ts_fail"])
    if not checks:
        problems.append("test declares no expectations")
    for key, op, want in checks:
        got = res[key]
        ok = {"==": got == want, ">=": got >= want, "<=": got <= want}[op]
        if not ok:
            problems.append("%s: wanted %s %d, got %d" % (key, op, want, got))
    if want_value is not None and (
            unordered(value) != unordered(want_value) if racing and path.endswith(".os")
            else value != want_value):
        problems.append("value: wanted %s, got %s" % (want_value, value))
    if path.endswith(".lisp") and res["halted"]:
        # Independent check: the reference interpreter must agree.
        with open(path) as f:
            ref = lispi.evaluate(f.read())
        if ref != value:
            problems.append("interpreter disagrees: it says %s, hardware says %s"
                            % (ref, value))
    stw = params.get("CONCURRENT", 1) == 0
    stw_first = None
    variants = [] if pinned else [("with caches (%s)" % label, cfg)
                                  for label, cfg in CACHE_CONFIGS]
    if "CONCURRENT" not in params and "GC_EAGER" not in params:
        variants += [(label, cfg) for label, cfg in GC_CONFIGS
                     if not (pinned and cfg.get("CACHE", 0) != params["CACHE"])]
    if "NCPU" not in params and not one_core:
        variants += [(label, cfg) for label, cfg in CORE_CONFIGS
                     if not (pinned and cfg.get("CACHE", 0) != params["CACHE"])
                     and not any(k in params for k in ("CONCURRENT", "GC_EAGER")
                                 if k in cfg)]
    for where, cfg in variants:
        # Several processors all running programs: only under the kernel,
        # or when the test starts them itself.
        race = racing or (cfg.get("NCPU", 1) > 1 and path.endswith(".os"))
        try:
            res2, value2 = simulate(path, dict(params, **cfg), name, CACHED_MAX_CYCLES)
        except RuntimeError as e:
            problems.append("%s: %s" % (where, e))
            continue
        if where == "with caches (as shipped)":
            res["cached_cycles"] = res2["cycles"]
        if res2["undefined"]:
            problems.append("%s: the result contains undefined (x) values" % where)
        if res2["timeout"]:
            problems.append("%s: timed out" % where)
        if res2["inv_fail"]:
            problems.append("%s: heap invariant violated %d time(s)"
                            % (where, res2["inv_fail"]))
        if res2["ts_fail"]:
            problems.append("%s: a register held a pointer into the old space "
                            "%d time(s)" % (where, res2["ts_fail"]))
        if res2["sec_fail"] and not any(c[0] == "sec_fail" for c in checks):
            problems.append("%s: the normal world reached secure memory %d time(s)"
                            % (where, res2["sec_fail"]))
        if (sorted(res2["console"]) if race else res2["console"]) != (
                sorted(res["console"]) if race else res["console"]):
            problems.append("%s: console is %s, but %s in the first run"
                            % (where, res2["console"], res["console"]))
        keys = list(RACE_KEYS if race else SAME_KEYS)
        keys += [r + "_val" for r in ("r1", "r2")
                 if res[r + "_tag"] not in POINTER_TAGS]
        if stw and not race and "NCPU" not in cfg:
            keys += [k for k in STW_KEYS if k not in keys]
        for key in keys:
            if res2[key] != res[key]:
                problems.append("%s: %s is %d, but %d in the first run"
                                % (where, key, res2[key], res[key]))
        if (unordered(value2) != unordered(value)) if race else (value2 != value):
            problems.append("%s: value is %s, but %s in the first run"
                            % (where, value2, value))
        if where == STW_PAIR[0]:
            stw_first = res2
        if where == STW_PAIR[1] and stw_first is not None and not race:
            for key in STW_KEYS:
                if res2[key] != stw_first[key]:
                    problems.append("%s: %s is %d, but %d without caches"
                                    % (where, key, res2[key], stw_first[key]))
    return shown, not problems, problems, res


def main():
    tests = sorted(glob.glob(os.path.join(ROOT, "tests", "*.s")))
    tests += sorted(glob.glob(os.path.join(ROOT, "tests", "lisp", "*.lisp")))
    tests += sorted(glob.glob(os.path.join(ROOT, "tests", "os", "*.os")))
    if len(sys.argv) > 1:       # run only the tests whose names contain a word
        tests = [t for t in tests if any(w in t for w in sys.argv[1:])]
    failed = 0
    print("%-20s %-5s %8s %8s %5s %9s %8s %9s" % (
        "test", "", "cycles", "instrs", "gcs", "gc cycles", "max wait", "cached"))
    jobs = int(os.environ.get("CONS64_JOBS", min(8, os.cpu_count() or 1)))
    pool = multiprocessing.Pool(max(1, jobs))
    for name, ok, problems, res in pool.imap(run_one, tests):
        print("%-20s %-5s %8s %8s %5s %9s %8s %9s" % (
            name, "PASS" if ok else "FAIL", res.get("cycles", "-"),
            res.get("instrs", "-"), res.get("gc", "-"), res.get("gc_cycles", "-"),
            res.get("pause_max", "-"), res.get("cached_cycles", "-")))
        for p in problems:
            print("    " + p)
        failed += not ok
    print("\n'cycles' is with the ideal one-cycle heap, 'cached' with the caches as "
          "shipped;\na test that sets CACHE itself shows only its own configuration."
          "\n'gc cycles' is how long the collector was at work, 'max wait' the "
          "longest\nunbroken stretch the processor spent waiting for it.")
    print("%d of %d tests passed" % (len(tests) - failed, len(tests)))
    sys.exit(1 if failed else 0)


if __name__ == "__main__":
    main()
