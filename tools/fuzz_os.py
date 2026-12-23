#!/usr/bin/env python3
"""Random programs as processes under the kernel, against the interpreter.

Usage: fuzz_os.py [systems [seed]]

Each system is three random Lisp programs (from the generator in fuzz.py)
linked with the kernel and run with a random time slice, sometimes as short
as one instruction. Being interrupted, saved, collected and resumed at
arbitrary points must not change what any program computes: each one has to
end with exactly what the reference interpreter says it should, or be ended
for exactly the fault the interpreter reports. About one program in five is
given a faulting last line, so that programs die next to ones that must not
be disturbed.

Every fourth system also runs behind a cache configuration and has to end
the same way, console and all.
"""
import os
import random
import sys

import run_tests
from run_tests import lispc, lispi
import fuzz

MAX_STEPS = 4000        # interpreter budget per program; longer ones are skipped
MAX_CYCLES = 40000000
PROGRAMS = 3
KILLED = {"trap: type": "killed 1", "trap: jump": "killed 4"}


def split_list(text):
    """The top-level items of a printed list."""
    assert text.startswith("(") and text.endswith(")"), text
    items, depth, cur = [], 0, ""
    for ch in text[1:-1]:
        if ch == " " and depth == 0:
            items.append(cur)
            cur = ""
            continue
        depth += ch == "("
        depth -= ch == ")"
        cur += ch
    return items + ([cur] if cur else [])


def main():
    count = int(sys.argv[1]) if len(sys.argv) > 1 else 50
    seed = int(sys.argv[2]) if len(sys.argv) > 2 else 1
    rng = random.Random(seed)
    os.makedirs(run_tests.BUILD, exist_ok=True)
    path = os.path.join(run_tests.BUILD, "fuzz.os")
    ran = failed = skipped = entries = faults = barriers = 0
    for n in range(count):
        programs, wants = [], []
        while len(programs) < PROGRAMS:
            text = fuzz.Gen(rng).program()
            if rng.random() < 0.2:      # some programs end in a fault
                text += rng.choice(["(+ 1 nil)\n", "(car 7)\n", "(funcall 3)\n"])
            try:
                want = lispi.evaluate(text, MAX_STEPS)
            except (lispc.CompileError, RecursionError, lispi.TooLong):
                continue
            if "#" in want or want == "trap: oom":   # code addresses differ
                continue
            programs.append(text)
            wants.append(want)
        quantum = rng.choice([1, 2, 3, 5, 8, 13, 21, 50, 120, 400])
        system = "; quantum: %d\n; param: AW=13\n" % quantum
        system += "".join(";;; program\n%s\n" % p for p in programs)
        with open(path, "w") as f:
            f.write(system)
        problems = []
        try:
            res, value = run_tests.simulate(path, {"AW": 13, "CACHE": 0}, "fuzz_os",
                                            MAX_CYCLES)
        except lispc.CompileError:
            skipped += 1        # e.g. a program redefines a library function
            continue
        ran += 1
        entries += res["kentries"]
        if res["timeout"]:
            problems.append("timed out")
        elif not res["halted"]:
            problems.append("the kernel trapped, cause %d" % res["cause"])
        else:
            got = {}
            for item in split_list(value):
                pid, _, rest = item[1:-1].partition(" ")
                got[int(pid)] = rest
            for i, want in enumerate(wants, 1):
                faults += want in KILLED
                want = KILLED.get(want, want)
                if got.get(i) != want:
                    problems.append("program %d: wanted %s, got %s"
                                    % (i, want, got.get(i)))
        for key in ("inv_fail", "ts_fail", "sec_fail", "undefined"):
            if res[key]:
                problems.append("%s = %d" % (key, res[key]))
        barriers += res["barriers"]
        # Every other system is run again another way: behind caches, with
        # a smaller heap and a background collection going on all the time,
        # or with the collector that stops the processor. The processes
        # must not be able to tell.
        again = []
        if n % 4 == 0:
            label, cfg = run_tests.CACHE_CONFIGS[(n // 4) % len(run_tests.CACHE_CONFIGS)]
            again.append(("with caches (%s)" % label, dict(cfg, AW=13)))
        if n % 4 == 2:
            again.append((("collecting all the time",
                           {"AW": 13, "CACHE": 0, "GC_EAGER": 1}),
                          ("collector stops the processor",
                           {"AW": 13, "CACHE": 0, "CONCURRENT": 0}))[(n // 4) % 2])
        for label, cfg in ([] if problems else again):
            res2, value2 = run_tests.simulate(path, cfg, "fuzz_os", 40 * MAX_CYCLES)
            barriers += res2["barriers"]
            same = all(res2[k] == res[k] for k in run_tests.SAME_KEYS)
            if value2 != value or not same or res2["console"] != res["console"]:
                problems.append("%s: got %s, but %s in the first run"
                                % (label, value2, value))
            for key in ("inv_fail", "ts_fail", "sec_fail", "undefined"):
                if res2[key]:
                    problems.append("%s: %s = %d" % (label, key, res2[key]))
        if problems:
            failed += 1
            keep = os.path.join(run_tests.BUILD, "fuzz_fail_%d_%d.os" % (seed, n))
            with open(keep, "w") as f:
                f.write(system)
            print("MISMATCH in system %d (quantum %d), saved as %s"
                  % (n, quantum, os.path.relpath(keep)))
            for p in problems:
                print("    " + p)
    print("%d systems of %d programs compared, %d mismatches (seed %d)"
          % (ran, PROGRAMS, failed, seed))
    print("%d entries into the kernel in all; %d programs were expected to be "
          "ended for a fault; %d systems skipped"
          % (entries, faults, skipped))
    print("the read barrier redirected %d loaded pointers" % barriers)
    sys.exit(1 if failed else 0)


if __name__ == "__main__":
    main()
