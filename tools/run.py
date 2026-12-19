#!/usr/bin/env python3
"""Compile (if Lisp), assemble and simulate one program, and print its result.

Usage: run.py program.lisp|program.s [AW=12] [LINEARIZE=1]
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
        res, value = run_tests.simulate(sys.argv[1], params)
    except (asm.AsmError, lispc.CompileError, RuntimeError) as e:
        sys.exit("%s: %s" % (sys.argv[1], e))
    if res["timeout"]:
        print("timed out after %d cycles" % res["cycles"])
    elif res["trapped"]:
        print("trap: %s" % run_tests.CAUSE_NAMES.get(res["cause"], res["cause"]))
    else:
        print(value)
    print("; %d instructions, %d cycles, %d collections (%d cycles collecting)"
          % (res["instrs"], res["cycles"], res["gc"], res["gc_cycles"]), file=sys.stderr)
    sys.exit(0 if res["halted"] else 1)


if __name__ == "__main__":
    main()
