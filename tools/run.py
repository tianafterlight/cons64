#!/usr/bin/env python3
"""Compile (if Lisp), assemble and simulate one program, and print its result.

Usage: run.py program.lisp|program.s|system.os [PARAM=value ...]

A .os file is the kernel plus several programs; see docs/OS.md. What the
programs write to the console is printed first, then how each one ended.

Parameters are those of rtl/cons64_top.v, for example AW=12, LINEARIZE=1,
CACHE=0 for the ideal one-cycle heap, PREFETCH=0 for no stride predictor, or
CONCURRENT=0 for a collector that stops the processor whenever it runs.
"""
import sys

import run_tests
from run_tests import asm, lispc


def main():
    if len(sys.argv) < 2:
        sys.exit(__doc__)
    params = {}
    for arg in sys.argv[2:]:
        key, _, val = arg.partition("=")
        params[key] = int(val)
    try:
        if sys.argv[1].endswith(".os"):
            with open(sys.argv[1]) as f:    # a system may name its own heap size
                params = dict(run_tests.parse_header(f.read())[0], **params)
        res, value = run_tests.simulate(sys.argv[1], params)
    except (asm.AsmError, lispc.CompileError, RuntimeError) as e:
        sys.exit("%s: %s" % (sys.argv[1], e))
    for line in res["console"]:
        print(line)
    if res["timeout"]:
        print("timed out after %d cycles" % res["cycles"])
    elif res["trapped"]:
        print("trap: %s" % run_tests.CAUSE_NAMES.get(res["cause"], res["cause"]))
    else:
        print(value)
    print("; %d instructions, %d cycles, %d collections (%d in the background)"
          % (res["instrs"], res["cycles"], res["gc"], res["gc_bg"]), file=sys.stderr)
    if res["gc"]:
        print("; the processor waited for the collector %d cycles in all, "
              "at most %d at a time"
              % (res["pause_total"], res["pause_max"]), file=sys.stderr)
    if res["kentries"]:
        print("; the normal world entered the kernel %d times" % res["kentries"],
              file=sys.stderr)
    if res["l1_acc"]:
        print("; L1 missed %d of %d heap accesses, L2 %d, L3 %d; "
              "%d of %d prefetched lines were used"
              % (res["l1_miss"], res["l1_acc"], res["l2_miss"], res["l3_miss"],
                 res["pf_used"], res["pf"]), file=sys.stderr)
    sys.exit(0 if res["halted"] else 1)


if __name__ == "__main__":
    main()
