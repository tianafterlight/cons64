#!/usr/bin/env python3
"""Run the cocotb testbench: build, run random programs, add up coverage.

    verif/run.py                       every configuration, the default seeds
    verif/run.py --seeds 20            20 programs for each configuration
    verif/run.py --config ideal smp4   only these configurations
    verif/run.py --seed 4711 --seeds 1 --config caches     one program again
    verif/run.py --sim verilator --code-coverage           line and toggle coverage too
    verif/run.py --asm tests/xchg.s --config ideal         a program of your own
    verif/run.py --update-baseline     record this run's coverage as the baseline

Needs cocotb (pip install -r verif/requirements.txt) and Icarus Verilog or
Verilator. Exit status is 0 only if every program matched the reference
model and every bin of the coverage plan was hit, except those listed with
a reason in waivers.py. With --config, --seeds or --asm the plan is not
expected to close, so holes are reported but do not fail the run unless
--closed is given.

A whole run is also compared with verif/baseline.json, the coverage of an
earlier run: a bin that was reached then and is not now fails the run, and
so does a module whose line, branch or condition coverage has gone down
(when --code-coverage measures it). A bin reached much less often than
before is reported. The baseline changes only with --update-baseline.

A failure leaves the program, the last events and the model's registers in
verif/failures/, and prints the command that runs that one program again.
"""
import argparse
import concurrent.futures
import copy
import json
import os
import shutil
import subprocess
import sys
import tempfile
import time

HERE = os.path.dirname(os.path.abspath(__file__))
ROOT = os.path.dirname(HERE)
sys.path.insert(0, HERE)

import cover     # noqa: E402
import waivers   # noqa: E402

SOURCES = ["cons64_top.v", "cons64_core.v", "cons64_gc.v", "cons64_memsys.v",
           "cons64_cache.v", "cons64_stride.v"]

TINY = {"CACHE": 1, "LINE_WORDS": 2, "L1_SETS": 2, "L2_SETS": 2, "L3_SETS": 4,
        "L2_LAT": 1, "L3_LAT": 1, "MEM_LAT": 2}
DIRECT = {"CACHE": 1, "LINE_WORDS": 4, "PF_DIST": 1, "L1_SETS": 2, "L1_WAYS": 1,
          "L2_SETS": 4, "L2_WAYS": 1, "L3_SETS": 8, "L3_WAYS": 1,
          "L2_LAT": 1, "L3_LAT": 2, "MEM_LAT": 3}

# name: (parameters, share of the seeds, clock cycles for one program)
# The heaps are small on purpose: 2^AW words in two halves of 2-word cells,
# so AW=6 is room for 16 cells, and the collector is never out of work.
CONFIGS = {
    "ideal":         ({"AW": 8, "CACHE": 0}, 3, 30000),
    "ideal-small":   ({"AW": 6, "CACHE": 0}, 2, 30000),
    "stop-world":    ({"AW": 7, "CACHE": 0, "CONCURRENT": 0}, 2, 30000),
    "eager":         ({"AW": 8, "CACHE": 0, "GC_EAGER": 1}, 2, 40000),
    "caches":        ({"AW": 10, "CACHE": 1}, 2, 60000),
    "caches-tiny":   (dict(TINY, AW=7), 2, 60000),
    "caches-direct": (dict(DIRECT, AW=8, GC_EAGER=1), 1, 80000),
    "caches-stop":   (dict(TINY, AW=7, CONCURRENT=0), 1, 60000),
    # one of the two checks on secure cells switched off, to see the other
    "memory-check-only": ({"AW": 8, "CACHE": 0, "SEC_CHECK": 2}, 2, 30000),
    "core-check-only":   (dict(TINY, AW=8, SEC_CHECK=1), 1, 60000),
    "smp2":          ({"AW": 8, "CACHE": 0, "NCPU": 2}, 2, 30000),
    "smp4":          ({"AW": 9, "CACHE": 0, "NCPU": 4}, 2, 30000),
    "smp2-stop":     ({"AW": 7, "CACHE": 0, "NCPU": 2, "CONCURRENT": 0}, 1, 30000),
    "smp3-eager-caches": (dict(TINY, AW=8, NCPU=3, GC_EAGER=1), 1, 80000),
    "smp4-caches":   ({"AW": 10, "CACHE": 1, "NCPU": 4}, 1, 80000),
    # very short programs that end in a fault in the secure world; see gen.py
    "faults":        ({"AW": 6, "CACHE": 0, "GEN": "brief"}, 12, 5000),
    # a list walked in a loop, which is what the stride predictor is for
    "walks":         (dict(TINY, AW=7, GEN="walk"), 1, 30000),
    "walks-smp3":    (dict(TINY, AW=8, NCPU=3, GC_EAGER=1, GEN="walk"), 1, 40000),
    # a collection at every allocation: the processors stop each other all
    # the time, in front of every kind of instruction
    "smp2-eager":    ({"AW": 8, "CACHE": 0, "NCPU": 2, "GC_EAGER": 1}, 2, 30000),
}
NOT_HARDWARE = ("GEN",)   # settings for the generator, not Verilog parameters
DEFAULTS = {"AW": 8, "NCPU": 1, "CACHE": 1, "CONCURRENT": 1, "GC_EAGER": 0, "SEC_CHECK": 3}
PER_JOB = 10          # programs in one run of the simulator (40 if they are short)


def runner_for(sim):
    # Verilator's makefile runs a helper with "python3". From inside a
    # virtual environment that can be a different Python that still picks up
    # this one's library, and then fails to start. Put this one first.
    here = os.path.dirname(sys.executable)
    if os.environ.get("PATH", "").split(os.pathsep)[0] != here:
        os.environ["PATH"] = here + os.pathsep + os.environ.get("PATH", "")
    from cocotb_tools.runner import get_runner
    return get_runner(sim)


def build(sim, name, params, build_root, rtl_dir, code_coverage):
    build_dir = os.path.join(build_root, sim, name)
    args = ["-g2012"]
    if sim == "verilator":
        args = ["--public-flat-rw", "-Wno-fatal", "-O2"]
        if code_coverage:
            args += ["--coverage"]
    log = os.path.join(build_root, sim, name + ".build.log")
    os.makedirs(os.path.dirname(log), exist_ok=True)
    # From nothing: what a failed build leaves behind looks finished to make.
    shutil.rmtree(build_dir, ignore_errors=True)
    runner = runner_for(sim)
    try:
        runner.build(
            sources=[os.path.join(rtl_dir, s) for s in SOURCES], includes=[rtl_dir],
            hdl_toplevel="cons64_top", build_args=args,
            parameters={k: v for k, v in params.items() if k not in NOT_HARDWARE},
            build_dir=build_dir, always=True, timescale=("1ns", "1ps"), log_file=log)
    except Exception as error:           # the runner raises on a failed command
        return name, None, "%s (see %s)" % (error, log)
    return name, runner, None


FAILDIR = os.path.join(HERE, "failures")


def run_job(job):
    """One run of the simulator: a few programs on one configuration."""
    name, params, built, seed, count, maxcyc, work, asm_file = job
    tag = "%s_%d" % (name, seed)
    job_dir = os.path.join(work, tag)
    os.makedirs(job_dir, exist_ok=True)
    out = os.path.join(job_dir, "result.json")
    env = {
        "C64_PARAMS": json.dumps(dict(DEFAULTS, **params)),
        "C64_SEED": str(seed), "C64_COUNT": str(count), "C64_MAXCYC": str(maxcyc),
        "C64_OUT": out, "C64_TAG": name, "C64_FAILDIR": FAILDIR,
        "PYTHONPATH": os.pathsep.join([HERE, os.environ.get("PYTHONPATH", "")]),
    }
    if asm_file:
        env["C64_ASM"] = os.path.abspath(asm_file)
    error = None
    try:
        # A copy, because a runner keeps the settings of its last test and
        # several of these run at once.
        copy.copy(built).test(
            test_module="test_cons64", hdl_toplevel="cons64_top",
            test_dir=job_dir, extra_env=env, results_xml=os.path.join(job_dir, "results.xml"),
            log_file=os.path.join(job_dir, "sim.log"))
    except Exception as err:
        error = str(err)
    if not os.path.exists(out):
        return name, seed, count, None, "the simulator did not finish: %s (see %s)" % (
            error, os.path.join(job_dir, "sim.log")), job_dir
    with open(out) as f:
        return name, seed, count, json.load(f), None, job_dir


def code_coverage_report(work, build_root, rtl_dir, out_dir):
    """Add up Verilator's coverage files and summarise them by kind and file.

    A point is a place in the source: a line, a branch, a term of a
    condition, or one bit of a signal going each way. It counts as covered
    if any instance of the module covered it in any configuration, so the
    three caches count once, and so do the processors.
    """
    dats = []
    for base, _, files in os.walk(work):
        dats += [os.path.join(base, f) for f in files if f == "coverage.dat"]
    if not dats:
        return "no coverage.dat files were written", None
    merged = os.path.join(work, "merged.dat")
    subprocess.run(["verilator_coverage", "--write", merged] + dats, check=True,
                   stdout=subprocess.DEVNULL)
    shutil.rmtree(out_dir, ignore_errors=True)
    subprocess.run(["verilator_coverage", "--annotate", out_dir, "--annotate-all",
                    "--annotate-min", "1", merged], check=True, stdout=subprocess.DEVNULL)
    # coverage.dat: one line per point, "C '<key/value pairs>' <count>"
    points = {}
    with open(merged) as f:
        for line in f:
            if not line.startswith("C '"):
                continue
            body, count = line[3:].rsplit("' ", 1)
            fields = dict(part.split("\x02", 1) for part in body.split("\x01") if "\x02" in part)
            kind = fields.get("page", "?").split("/")[0]
            name = os.path.basename(fields.get("f", "?"))
            key = (kind, name, fields.get("l"), fields.get("n"), fields.get("o"))
            points[key] = points.get(key, 0) + int(count)
    table = {}
    for (kind, name, *_), count in points.items():
        row = table.setdefault((name, kind), [0, 0])
        row[1] += 1
        row[0] += 1 if count else 0
    names = {"v_line": "line", "v_branch": "branch", "v_expr": "condition", "v_toggle": "toggle"}
    table = {(name, names.get(kind, kind)): row for (name, kind), row in table.items()}
    with open(os.path.join(work, "uncovered.txt"), "w") as f:
        for (kind, name, line, col, what), count in sorted(
                points.items(), key=lambda kv: (kv[0][1], kv[0][0], int(kv[0][2] or 0))):
            if not count and kind != "v_toggle":
                f.write("%s:%s  %s  %s\n" % (name, line, names.get(kind, kind), what or ""))
    code = {}
    for (name, kind), (hit, total) in table.items():
        code.setdefault(name, {})[kind] = [hit, total]
    lines = ["%-20s %-10s %8s %8s %7s" % ("file", "kind", "hit", "points", "")]
    totals = {}
    for (name, kind), (hit, total) in sorted(table.items()):
        lines.append("%-20s %-10s %8d %8d %6.1f%%" % (name, kind, hit, total, 100.0 * hit / total))
        t = totals.setdefault(kind, [0, 0])
        t[0] += hit
        t[1] += total
    for kind, (hit, total) in sorted(totals.items()):
        lines.append("%-20s %-10s %8d %8d %6.1f%%" % ("all", kind, hit, total, 100.0 * hit / total))
    lines.append("annotated source: %s" % out_dir)
    lines.append("lines, branches and conditions never reached: %s" %
                 os.path.join(work, "uncovered.txt"))
    return "\n".join(lines), code


def against_baseline(base, cov, code):
    """Compare this run with the recorded one. Returns (what was lost, which
    fails the run; what is only worth knowing)."""
    lost, notes = [], []
    weaker, gained = [], 0
    for grp, bins in base["bins"].items():
        now = cov.goal.get(grp, {})
        for name, before in bins.items():
            if not before:
                continue
            n = now.get(name)
            if n is None:
                lost.append("%s / %s  (no longer in the plan)" % (grp, name))
            elif not n:
                lost.append("%s / %s  (reached %d times before)" % (grp, name, before))
            elif before >= 20 and n * 4 < before:
                weaker.append("%s / %s  (%d times, was %d)" % (grp, name, n, before))
    for grp, bins in cov.goal.items():
        was = base["bins"].get(grp, {})
        gained += sum(1 for name, n in bins.items() if n and not was.get(name))
    if gained:
        notes.append("%d bins reached that the baseline does not have" % gained)
    for text in weaker[:20]:
        notes.append("reached much less often: " + text)
    if len(weaker) > 20:
        notes.append("... and %d more reached much less often" % (len(weaker) - 20))
    if code and base.get("code"):
        for name, kinds in sorted(base["code"].items()):
            for kind, (hit, total) in sorted(kinds.items()):
                if kind == "toggle":
                    continue          # reported, but too noisy to hold a run to
                h, t = code.get(name, {}).get(kind, (0, 0))
                before, now = 100.0 * hit / total, (100.0 * h / t if t else 0.0)
                if now < before - 0.05:
                    lost.append("%s %s coverage  (%.1f%%, was %.1f%%)" % (name, kind, now, before))
    return lost, notes


def write_baseline(path, cov, programs, code):
    old = {}
    if os.path.exists(path):
        with open(path) as f:
            old = json.load(f)
    data = {"what": "coverage of a whole run of verif/run.py; see verif/README.md",
            "programs": programs,
            "bins": {grp: dict(bins) for grp, bins in cov.goal.items()},
            # code coverage is only measured under Verilator: keep the last one
            "code": code or old.get("code", {})}
    with open(path, "w") as f:
        json.dump(data, f, indent=1, sort_keys=False)
        f.write("\n")


def main():
    global FAILDIR
    ap = argparse.ArgumentParser(description=__doc__.split("\n\n")[0])
    ap.add_argument("--sim", default="icarus", choices=["icarus", "verilator"])
    ap.add_argument("--seeds", type=int, help="programs for each share of a configuration "
                    "(default 50; a configuration with share 3 runs 3 times as many)")
    ap.add_argument("--seed", type=int, default=1, help="first seed")
    ap.add_argument("--config", nargs="+", choices=list(CONFIGS), metavar="NAME")
    ap.add_argument("--maxcyc", type=int, help="clock cycles for one program")
    ap.add_argument("--jobs", type=int, default=os.cpu_count() or 2)
    ap.add_argument("--asm", help="run this assembly file instead of random programs")
    ap.add_argument("--build-dir", help="where to build (Verilator needs a path without spaces)")
    ap.add_argument("--rtl", default=os.path.join(ROOT, "rtl"), help="the hardware to test")
    ap.add_argument("--code-coverage", action="store_true",
                    help="with --sim verilator: line, branch and toggle coverage")
    ap.add_argument("--closed", action="store_true", help="fail on coverage holes even "
                    "when only part of the configurations or seeds were run")
    ap.add_argument("--report", default=os.path.join(HERE, "coverage.txt"),
                    help="where to write the coverage report")
    ap.add_argument("--failures", default=FAILDIR,
                    help="folder for the programs that fail (emptied first)")
    ap.add_argument("--baseline", default=os.path.join(HERE, "baseline.json"),
                    help="the recorded coverage a whole run is compared with")
    ap.add_argument("--update-baseline", action="store_true",
                    help="record this run's coverage as the baseline (a whole, passing run)")
    ap.add_argument("--list", action="store_true", help="list the configurations")
    args = ap.parse_args()

    if args.list:
        for name, (params, share, maxcyc) in CONFIGS.items():
            print("%-20s x%d  %s" % (name, share, " ".join("%s=%s" % kv for kv in params.items())))
        return 0
    names = args.config or list(CONFIGS)
    whole = not (args.config or args.seeds or args.asm) or args.closed
    seeds = 1 if args.asm else (args.seeds or 50)

    build_root = args.build_dir or os.path.join(ROOT, "sim_build")
    rtl_dir = os.path.abspath(args.rtl)
    if args.sim == "verilator":
        if " " in sys.prefix:
            sys.exit("Verilator builds with make, which cannot handle spaces in paths, and "
                     "this Python is in one:\n  %s\nUse a virtual environment at a path "
                     "without spaces." % sys.prefix)
        if " " in os.path.abspath(build_root):
            build_root = os.path.join(tempfile.gettempdir(), "cons64_sim_build")
            print("building in %s (the repository's path has spaces)" % build_root)
        if " " in rtl_dir:
            copy = os.path.join(build_root, "rtl")
            shutil.rmtree(copy, ignore_errors=True)
            shutil.copytree(rtl_dir, copy)
            rtl_dir = copy
    work = os.path.join(build_root, "runs_%s" % args.sim)
    shutil.rmtree(work, ignore_errors=True)
    os.makedirs(work)
    FAILDIR = os.path.abspath(args.failures)
    shutil.rmtree(FAILDIR, ignore_errors=True)

    started = time.time()
    with concurrent.futures.ThreadPoolExecutor(args.jobs) as pool:
        built = list(pool.map(lambda n: build(args.sim, n, CONFIGS[n][0], build_root, rtl_dir,
                                              args.code_coverage), names))
    dirs = {}
    for name, runner, error in built:
        if error:
            sys.exit("%s: build failed: %s" % (name, error))
        dirs[name] = runner
    print("built %d configurations with %s in %.0f s" % (len(names), args.sim,
                                                        time.time() - started))

    jobs = []
    for name in names:
        params, share, maxcyc = CONFIGS[name]
        total = seeds * (1 if args.asm else share)
        # every configuration gets seeds of its own
        first = args.seed + (0 if args.config and len(names) == 1
                             else 100000 * list(CONFIGS).index(name))
        per_job = PER_JOB * (4 if maxcyc < 10000 else 1)
        for at in range(0, total, per_job):
            jobs.append((name, params, dirs[name], first + at,
                         min(per_job, total - at), args.maxcyc or maxcyc, work, args.asm))

    cov = cover.Coverage()
    rows, failures, ends = {}, [], {}
    started = time.time()
    with concurrent.futures.ThreadPoolExecutor(args.jobs) as pool:
        for name, seed, count, data, error, job_dir in pool.map(run_job, jobs):
            row = rows.setdefault(name, {"programs": 0, "events": 0, "cycles": 0, "gap": 0,
                                         "deep": 0, "bad": 0})
            if error:
                failures.append("%s seeds %d..%d: %s" % (name, seed, seed + count - 1, error))
                row["bad"] += count
                continue
            cov.add(data)
            for r in data["meta"]["results"]:
                row["programs"] += 1
                row["events"] += r["events"]
                row["cycles"] += r["cycles"]
                row["gap"] = max(row["gap"], r["gap"])
                row["deep"] += r["deep"]
                kind = r["end"].split(":")[0]
                ends[kind] = ends.get(kind, 0) + 1
                if r["end"] == "MISMATCH":
                    row["bad"] += 1
            for text in data["meta"]["failures"]:
                seed_no = text.split()[1].rstrip(":")
                failures.append("%s %s\n    again: verif/run.py --sim %s --config %s --seed %s "
                                "--seeds 1" % (name, text, args.sim, name, seed_no))

    print("\n%-20s %9s %10s %11s %8s %9s %s" % ("configuration", "programs", "events",
                                                "cycles", "heap", "longest", "mismatches"))
    print("%-20s %9s %10s %11s %8s %9s" % ("", "", "", "", "checks", "wait"))
    total = {"programs": 0, "events": 0, "cycles": 0, "deep": 0, "bad": 0}
    for name in names:
        r = rows.get(name)
        if not r:
            continue
        print("%-20s %9d %10d %11d %8d %9d %5d" % (name, r["programs"], r["events"],
                                                    r["cycles"], r["deep"], r["gap"], r["bad"]))
        for k in total:
            total[k] += r[k]
    print("%-20s %9d %10d %11d %8d %9s %5d" % ("all", total["programs"], total["events"],
                                               total["cycles"], total["deep"], "", total["bad"]))
    print("how the programs ended: " + ", ".join("%s %d" % kv for kv in sorted(ends.items())))
    print("simulated in %.0f s" % (time.time() - started))

    waived = {key: why for key, why in waivers.WAIVED.items()}
    report = cov.report(waived)
    matrix = cov.matrix_report(waived)
    with open(args.report, "w") as f:
        f.write(matrix + "\n\n" + report + "\n")
    holes = [h for h in cov.holes() if h not in waived]
    stale = [h for h in waived if cov.goal[h[0]][h[1]]]
    hit, planned = cov.totals()
    print("\nfunctional coverage: %d of %d bins hit, %d waived, %d holes  (%s)" % (
        hit, planned, len(waived) - len(stale), len(holes), os.path.relpath(args.report)))
    for grp, name in holes[:40]:
        print("    hole: %s / %s" % (grp, name))
    if len(holes) > 40:
        print("    ... and %d more" % (len(holes) - 40))
    for grp, name in stale:
        print("    waived but hit: %s / %s" % (grp, name))
    unplanned = sum(len(b) for b in cov.unplanned.values())
    if unplanned:
        print("    %d things happened that the plan does not list; see the report" % unplanned)
    print("\n" + matrix)

    code = None
    if args.code_coverage and args.sim == "verilator":
        print("\ncode coverage (Verilator):")
        text, code = code_coverage_report(work, build_root, rtl_dir,
                                          os.path.join(build_root, "annotated"))
        print(text)

    lost = []
    # Only the run the baseline was recorded from can be held to it.
    everything = not (args.config or args.seeds or args.asm)
    if everything and os.path.exists(args.baseline) and not args.update_baseline:
        with open(args.baseline) as f:
            base = json.load(f)
        lost, notes = against_baseline(base, cov, code)
        print("\nagainst the baseline (%s, %d programs): %d lost" % (
            os.path.relpath(args.baseline), base.get("programs", 0), len(lost)))
        for text in lost:
            print("    lost: " + text)
        for text in notes:
            print("    " + text)

    if failures:
        print("\n%d FAILURES" % len(failures))
        for text in failures:
            print("  " + text)
        return 1
    if whole and (holes or stale or unplanned):
        print("\nFAILED: the coverage plan is not closed")
        return 1
    if lost:
        print("\nFAILED: coverage has gone down since the baseline was recorded. If that is "
              "meant, record a new one with --update-baseline")
        return 1
    if args.update_baseline:
        if not everything:
            print("\nthe baseline is only recorded from a whole run; not written")
            return 1
        write_baseline(args.baseline, cov, total["programs"], code)
        print("\nbaseline recorded in %s" % os.path.relpath(args.baseline))
    print("\nPASSED" + ("" if whole else " (coverage not required to close for a partial run)"))
    return 0


if __name__ == "__main__":
    sys.exit(main())
