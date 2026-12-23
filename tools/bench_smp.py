#!/usr/bin/env python3
"""Measure what more processors buy.

Four copies of one program run as processes under the kernel, on hardware
with one, two and four processors. Three programs are tried:

    registers   a loop that adds numbers up and never touches the heap
    calls       (fib 15): every call pushes a frame, and frames are cells
    lists       builds a list of 100 numbers and adds it up, 40 times

Each is run with a short time slice (200 instructions, about what the kernel
itself spends on one switch) and a long one (2000), with the ideal one-cycle
heap and behind the caches as shipped.

The table gives the clock cycles until the last process has ended, and how
many times faster that is than on one processor. All processors share one
heap, one collector and one way into memory, and only one of them can be in
the kernel at a time, so four processors are never four times faster.

Usage: bench_smp.py
"""
import multiprocessing
import os

import run_tests

PROGRAMS = [
    ("registers", "72006000", """
(defun count (n acc) (if (eq n 0) acc (count (- n 1) (+ acc n))))
(count 12000 0)
"""),
    ("calls", "610", """
(defun fib (n) (if (< n 2) n (+ (fib (- n 1)) (fib (- n 2)))))
(fib 15)
"""),
    ("lists", "202000", """
(defun iota (n acc) (if (eq n 0) acc (iota (- n 1) (cons n acc))))
(defun sum (l acc) (if (null l) acc (sum (cdr l) (+ acc (car l)))))
(defun rep (k acc) (if (eq k 0) acc (rep (- k 1) (+ acc (sum (iota 100 nil) 0)))))
(rep 40 0)
"""),
]
COPIES = 4
CORES = (1, 2, 4)
SLICES = (200, 2000)
MAX_CYCLES = 60000000


def one(job):
    name, want, text, quantum, cache, cores = job
    tag = "bench_smp_%s_%d_%d_%d" % (name, quantum, cache, cores)
    path = os.path.join(run_tests.BUILD, tag + ".os")
    with open(path, "w") as f:
        f.write("; quantum: %d\n" % quantum + (";;; program" + text) * COPIES)
    res, value = run_tests.simulate(
        path, {"AW": 12, "CACHE": cache, "NCPU": cores}, tag, MAX_CYCLES)
    ends = "(%s)" % " ".join("(%d %s)" % (i, want) for i in range(1, COPIES + 1))
    good = (res["halted"] and not res["inv_fail"] and not res["ts_fail"]
            and not res["sec_fail"]
            and run_tests.unordered(value) == run_tests.unordered(ends))
    return res["cycles"], good


def main():
    os.makedirs(run_tests.BUILD, exist_ok=True)
    rows = [(name, want, text, quantum, cache)
            for name, want, text in PROGRAMS for quantum in SLICES for cache in (0, 1)]
    jobs = [row + (cores,) for row in rows for cores in CORES]
    # Build the simulators one at a time before they are all wanted at once.
    for cache in (0, 1):
        for cores in CORES:
            run_tests.build_sim({"AW": 12, "CACHE": cache, "NCPU": cores})
    workers = int(os.environ.get("CONS64_JOBS", min(8, os.cpu_count() or 1)))
    with multiprocessing.Pool(max(1, workers)) as pool:
        results = dict(zip(jobs, pool.map(one, jobs)))
    print("%-10s %-6s %-7s %10s %10s %7s %10s %7s" % (
        "program", "slice", "memory", "1 proc.", "2 proc.", "", "4 proc.", ""))
    for row in rows:
        name, _, _, quantum, cache = row
        cycles = [results[row + (cores,)] for cores in CORES]
        print("%-10s %-6d %-7s %10d %10d %6.2fx %10d %6.2fx%s" % (
            name, quantum, "caches" if cache else "ideal", cycles[0][0],
            cycles[1][0], cycles[0][0] / cycles[1][0],
            cycles[2][0], cycles[0][0] / cycles[2][0],
            "" if all(good for _, good in cycles) else "   WRONG RESULT"))


if __name__ == "__main__":
    main()
