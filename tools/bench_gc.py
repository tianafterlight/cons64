#!/usr/bin/env python3
"""Measure what collecting in the background buys and what it costs.

The program keeps a table of 400 entries (800 cells) alive for its whole
run, and meanwhile builds and drops 600 short lists while looking entries up
in the table. Every collection has to move the table. The program is run
with the collector that stops the processor (CONCURRENT=0) and with the one
that works in the background (the default), in three heap sizes, with the
ideal one-cycle heap and behind the caches as shipped.

For each run the table gives the total clock cycles, the number of
collections, the longest unbroken stretch the processor spent waiting for
the collector, and all such waiting added up.

Usage: bench_gc.py
"""
import os

import run_tests

PROGRAM = """
(defun build (n acc)
  (if (= n 0) acc (build (- n 1) (cons (cons n (* n n)) acc))))
(defun range (n acc) (if (= n 0) acc (range (- n 1) (cons n acc))))
(defun sum (l acc) (if (null l) acc (sum (cdr l) (+ acc (car l)))))
(defun lookup (k l)
  (if (null l) 0
      (if (= (car (car l)) k) (cdr (car l)) (lookup k (cdr l)))))
(defun work (i k table acc)
  (if (= i 0) acc
      (work (- i 1) (if (= k 40) 1 (+ k 1)) table
            (+ acc (+ (sum (range 20 nil) 0) (lookup k table))))))
(work 600 1 (build 400 nil) 0)
"""
WANT = "458100"
MAX_CYCLES = 40000000


def main():
    os.makedirs(run_tests.BUILD, exist_ok=True)
    path = os.path.join(run_tests.BUILD, "bench_gc.lisp")
    with open(path, "w") as f:
        f.write(PROGRAM)
    print("%-22s %-11s %-16s %10s %6s %9s %10s" % (
        "heap", "memory", "collector", "cycles", "gcs", "max wait", "all waits"))
    for aw, share in ((14, "a fifth"), (13, "two fifths"), (12, "four fifths")):
        for cache, memory in ((0, "ideal"), (1, "caches")):
            for conc, collector in ((0, "stops processor"), (1, "background")):
                res, value = run_tests.simulate(
                    path, {"AW": aw, "CACHE": cache, "CONCURRENT": conc},
                    "bench_gc", MAX_CYCLES)
                bad = (value != WANT or not res["halted"] or res["inv_fail"]
                       or res["ts_fail"])
                print("%-22s %-11s %-16s %10d %6d %9d %10d%s" % (
                    "%d cells, %s live" % (1 << (aw - 2), share), memory,
                    collector, res["cycles"], res["gc"], res["pause_max"],
                    res["pause_total"], "   WRONG RESULT" if bad else ""))


if __name__ == "__main__":
    main()
