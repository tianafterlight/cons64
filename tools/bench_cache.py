#!/usr/bin/env python3
"""Measure what the caches and the stride predictor do to a list walk.

The program builds four lists of N cells whose cells are interleaved in
memory, with an irregular amount of garbage between them, and then walks the
first list REPEATS times, adding up its elements. It is run with three
memory layouts:

    scattered     walk the list as it was built, with no collection
    interleaved   collect first with LINEARIZE=0 (plain breadth-first copy):
                  the garbage is gone but the four lists alternate cell by cell
    in order      collect first with LINEARIZE=1 (cdr-chasing): the list being
                  walked is one run of consecutive cells

and three memory systems: the ideal one-cycle heap, the caches alone, and
the caches with the stride predictor. The cost of the walk is the run's
cycle count minus the cycle count of the same run with zero walks.

The layouts are only what they say if nothing is collected unless the
program asks, so the runs use the collector that stops the processor
(CONCURRENT=0). Pass CONCURRENT=1 to see what the background collector
makes of the first layout: it starts on its own near the end of the build
and leaves the list partly in order.

Usage: bench_cache.py [N=500] [REPEATS=10] [PARAM=value ...]
"""
import os
import sys

import run_tests

PROGRAM = """
    li   r13, 0
    li   r8, {n}
    li   r9, 0
    li   r10, 0
build:
    beq  r8, r13, built
    cons r1, r8, r1
    cons r2, r8, r2
    cons r3, r8, r3
    cons r4, r8, r4
    add  r11, r9, r10       ; garbage cells this round: 0 to 6, period 15
junk:
    beq  r11, r13, junked
    cons r6, r8, nil
    addi r11, r11, -1
    jmp  junk
junked:
    addi r9, r9, 1
    li   r6, 3
    bne  r9, r6, pok
    li   r9, 0
pok:
    addi r10, r10, 1
    li   r6, 5
    bne  r10, r6, qok
    li   r10, 0
qok:
    addi r8, r8, -1
    jmp  build
built:
    mov  r6, nil
    {gc}
    li   r12, {repeats}
    li   r5, 0
rep:
    beq  r12, r13, done
    mov  r7, r1
walk:
    btag r7, nil, wdone
    car  r6, r7
    add  r5, r5, r6
    cdr  r7, r7
    jmp  walk
wdone:
    addi r12, r12, -1
    jmp  rep
done:
    mov  r1, r5
    halt
"""

LAYOUTS = [
    ("scattered", "nop", 1),
    ("interleaved", "gc", 0),
    ("in order", "gc", 1),
]
SYSTEMS = [
    ("ideal heap", {"CACHE": 0}),
    ("caches", {"CACHE": 1, "PREFETCH": 0}),
    ("caches + predictor", {"CACHE": 1, "PREFETCH": 1}),
]


def run(n, repeats, gc, params):
    path = os.path.join(run_tests.BUILD, "bench.s")
    os.makedirs(run_tests.BUILD, exist_ok=True)
    with open(path, "w") as f:
        f.write(PROGRAM.format(n=n, repeats=repeats, gc=gc))
    res, _ = run_tests.simulate(path, params, "bench", run_tests.CACHED_MAX_CYCLES)
    want = repeats * n * (n + 1) // 2
    if not res["halted"] or res["r1_val"] != want or res["inv_fail"]:
        sys.exit("bench: wrong result %r with %r" % (res, params))
    return res


def main():
    args = [a for a in sys.argv[1:] if "=" not in a]
    extra = {k: int(v) for k, v in (a.split("=") for a in sys.argv[1:] if "=" in a)}
    n = int(args[0]) if args else 500
    repeats = int(args[1]) if len(args) > 1 else 10
    extra.setdefault("AW", 14)
    extra.setdefault("CONCURRENT", 0)
    print("%d-cell list walked %d times; cycles per cell visited\n" % (n, repeats))
    print("| Layout | %s |" % " | ".join(s for s, _ in SYSTEMS))
    print("|---|%s" % ("---|" * len(SYSTEMS)))
    detail = []
    for layout, gc, linearize in LAYOUTS:
        row = []
        for system, cfg in SYSTEMS:
            params = dict(extra, LINEARIZE=linearize, **cfg)
            base = run(n, 0, gc, params)
            full = run(n, repeats, gc, params)
            per_cell = (full["cycles"] - base["cycles"]) / float(n * repeats)
            row.append("%.1f" % per_cell)
            if cfg["CACHE"]:
                d = {k: full[k] - base[k] for k in
                     ("l1_acc", "l1_miss", "l2_miss", "l3_miss", "pf", "pf_used")}
                detail.append((layout, system, d))
        print("| %s | %s |" % (layout, " | ".join(row)))
    print("\nDuring the walks only:\n")
    print("| Layout | Memory system | L1 misses | L2 misses | L3 misses "
          "| Prefetches | Prefetches used |")
    print("|---|---|---|---|---|---|---|")
    for layout, system, d in detail:
        print("| %s | %s | %d of %d | %d | %d | %d | %d |" % (
            layout, system, d["l1_miss"], d["l1_acc"], d["l2_miss"],
            d["l3_miss"], d["pf"], d["pf_used"]))


if __name__ == "__main__":
    main()
