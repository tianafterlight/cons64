#!/usr/bin/env python3
"""Differential fuzzer for the Lisp compiler.

Generates random, well-typed Lisp programs and checks that the compiled
program, run on the simulated processor, prints the same value as the
reference interpreter (tools/lispi.py). Each program is run with the default
heap, with a small heap so that collections happen in the middle of compiled
code, and with the small heap behind one of the cache configurations from
run_tests.py. In the small heap, running out of memory is accepted, but the
cached run has to end the same way as the uncached one.

The collector normally works in the background. Two more runs vary that: the
default heap with a background collection going on all the time, and the
small heap with either that or the collector that stops the processor. All
of them have to end the same way, running out of memory included.

Usage: fuzz.py [count=200] [seed=1]
"""
import os
import random
import sys

import lispc
import lispi
import run_tests

MAX_VARS = 7
MAX_STEPS = 100000     # interpreter budget; longer programs are skipped
MAX_CYCLES = 2000000   # simulator budget; a timeout is inconclusive
SMALL_AW = 6     # a heap with room for 16 cells


class Gen:
    def __init__(self, rng):
        self.r = rng
        self.fns = []      # (name, [parameter kinds], return type)
        self.nvars = 0
        self.counter = 0

    def fresh(self, prefix):
        self.counter += 1
        return "%s%d" % (prefix, self.counter)

    def vars_of(self, env, typ):
        return [v for v, t in env.items() if t == typ]

    def room(self, n):
        return self.nvars + n <= MAX_VARS

    # ---- integers ----

    def const(self):
        if self.r.random() < 0.1:
            return str(self.r.choice([100000, -100000, 131071, 131072, -131073,
                                      9999999, 1 << 40, -(1 << 45)]))
        return str(self.r.randint(-20, 20))

    def int_leaf(self, env):
        vs = self.vars_of(env, "int")
        if vs and self.r.random() < 0.6:
            return self.r.choice(vs)
        return self.const()

    def int(self, d, env):
        if d <= 0:
            return self.int_leaf(env)
        r = self.r
        k = r.randint(0, 15)
        if k <= 2:
            op = r.choice(["+", "-", "*"])
            return "(%s %s %s)" % (op, self.int(d - 1, env), self.int(d - 1, env))
        if k == 3:
            return "(%s %s %s %s)" % (r.choice(["+", "*", "-"]), self.int(d - 1, env),
                                      self.int(d - 1, env), self.int(d - 1, env))
        if k == 4:
            return "(if %s %s %s)" % (self.cond(d - 1, env), self.int(d - 1, env),
                                      self.int(d - 1, env))
        if k == 5 and self.room(1):
            return self.let(d, env, "int")
        if k == 6:
            vs = self.vars_of(env, "int")
            if vs:
                return "(progn (setq %s %s) %s)" % (r.choice(vs), self.int(d - 1, env),
                                                    self.int(d - 1, env))
        if k == 7:
            lst = self.list(d - 1, env)
            if self.room(1):
                v = self.fresh("l")
                return "(let ((%s %s)) (if (consp %s) (car %s) %s))" % (
                    v, lst, v, v, self.int(d - 1, env))
        if k == 8:
            call = self.call(d, env, "int")
            if call:
                return call
        if k == 9:
            return "(%s %s)" % (r.choice(["1+", "1-", "-"]), self.int(d - 1, env))
        if k == 10:
            return "(cond (%s %s) (%s %s) (t %s))" % (
                self.cond(d - 1, env), self.int(d - 1, env), self.cond(d - 1, env),
                self.int(d - 1, env), self.int(d - 1, env))
        if k == 11 and self.room(2):
            i, acc = self.fresh("i"), self.fresh("a")
            self.nvars += 2
            inner = dict(env)
            init = self.int(d - 1, env)
            inner[i] = inner[acc] = "int"
            step = self.int(d - 1, inner)
            self.nvars -= 2
            return ("(let ((%s 0) (%s %s)) (while (< %s %d) (setq %s %s) (setq %s (+ %s 1))) %s)"
                    % (i, acc, init, i, r.randint(0, 5), acc, step, i, i, acc))
        if k == 12 and self.room(3):
            i, acc = self.fresh("i"), self.fresh("a")
            init = self.int(d - 1, env)
            self.nvars += 3
            inner = dict(env)
            inner[i] = inner[acc] = "int"
            step = self.int(d - 1, inner)
            self.nvars -= 3
            return "(let ((%s %s)) (dotimes (%s %d) (setq %s %s)) %s)" % (
                acc, init, i, r.randint(0, 5), acc, step, acc)
        if k == 13:
            vs = self.vars_of(env, "int")
            if vs:
                # read a variable, then assign it in a later operand
                v = r.choice(vs)
                return "(%s %s (progn (setq %s %s) %s))" % (
                    r.choice(["+", "-", "*"]), v, v, self.int(d - 1, env),
                    self.int(d - 1, env))
            return "(or %s %s)" % (self.int(d - 1, env), self.int(d - 1, env))
        if k == 14:
            return "(if (and %s %s) %s %s)" % (
                self.cond(d - 1, env), self.cond(d - 1, env),
                self.int(d - 1, env), self.int(d - 1, env))
        return self.int_leaf(env)

    # ---- lists of integers ----

    def list_leaf(self, env):
        vs = self.vars_of(env, "list")
        if vs and self.r.random() < 0.6:
            return self.r.choice(vs)
        if self.r.random() < 0.4:
            return "nil"
        return "'(%s)" % " ".join(str(self.r.randint(-9, 9))
                                  for _ in range(self.r.randint(1, 4)))

    def list(self, d, env):
        if d <= 0:
            return self.list_leaf(env)
        r = self.r
        k = r.randint(0, 9)
        if k == 0:
            vs = self.vars_of(env, "int")
            if vs and r.random() < 0.5:
                v = r.choice(vs)
                return "(cons %s (progn (setq %s %s) %s))" % (
                    v, v, self.int(d - 1, env), self.list(d - 1, env))
        if k <= 1:
            return "(cons %s %s)" % (self.int(d - 1, env), self.list(d - 1, env))
        if k == 2:
            return "(list %s)" % " ".join(self.int(d - 1, env)
                                          for _ in range(r.randint(0, 4)))
        if k == 3:
            return "(cdr %s)" % self.list(d - 1, env)
        if k == 4:
            return "(if %s %s %s)" % (self.cond(d - 1, env), self.list(d - 1, env),
                                      self.list(d - 1, env))
        if k == 5 and self.room(1):
            return self.let(d, env, "list")
        if k == 6:
            vs = self.vars_of(env, "list")
            if vs:
                v = r.choice(vs)
                if r.random() < 0.5:
                    return "(progn (setq %s %s) %s)" % (v, self.list(d - 1, env),
                                                        self.list(d - 1, env))
                return "(progn (if (consp %s) (%s %s %s) nil) %s)" % (
                    v, "rplaca", v, self.int(d - 1, env), self.list(d - 1, env))
        if k == 7:
            call = self.call(d, env, "list")
            if call:
                return call
        return self.list_leaf(env)

    # ---- conditions ----

    def cond(self, d, env):
        r = self.r
        k = r.randint(0, 11)
        if d <= 0 or k <= 3:
            return "(%s %s %s)" % (r.choice(["<", ">", "<=", ">=", "=", "eq"]),
                                   self.int(d - 1, env), self.int(d - 1, env))
        if k == 4:
            return "(%s %s)" % (r.choice(["null", "consp", "atom", "not"]),
                                self.list(d - 1, env))
        if k == 5:
            return "(not %s)" % self.cond(d - 1, env)
        if k in (6, 7):
            return "(%s %s %s)" % (r.choice(["and", "or"]), self.cond(d - 1, env),
                                   self.cond(d - 1, env))
        if k == 8:
            return "(zerop %s)" % self.int(d - 1, env)
        if k == 9:
            return self.list(d - 1, env)
        if k == 10:
            return "(numberp %s)" % r.choice([self.int(d - 1, env), self.list(d - 1, env)])
        return r.choice(["t", "nil"])

    # ---- shared ----

    def let(self, d, env, typ):
        r = self.r
        n = 2 if (self.room(2) and r.random() < 0.4) else 1
        kind = r.choice(["let", "let*"])
        names, inits = [], []
        inner = dict(env)
        scope = env
        for _ in range(n):
            v = self.fresh("v")
            t = r.choice(["int", "list"])
            inits.append(self.int(d - 1, scope) if t == "int" else self.list(d - 1, scope))
            names.append(v)
            inner[v] = t
            self.nvars += 1
            if kind == "let*":
                scope = dict(inner)
        body = self.int(d - 1, inner) if typ == "int" else self.list(d - 1, inner)
        self.nvars -= n
        binds = " ".join("(%s %s)" % b for b in zip(names, inits))
        return "(%s (%s) %s)" % (kind, binds, body)

    def call(self, d, env, typ):
        fns = [f for f in self.fns if f[2] == typ]
        if not fns:
            return None
        name, kinds, _ = self.r.choice(fns)
        args = []
        for kind in kinds:
            if kind == "small":
                args.append(str(self.r.randint(0, 12)))
            elif kind == "int":
                args.append(self.int(d - 1, env))
            else:
                args.append(self.list(d - 1, env))
        if self.r.random() < 0.25:
            return "(funcall #'%s %s)" % (name, " ".join(args))
        return "(%s %s)" % (name, " ".join(args))

    def defun(self, d):
        r = self.r
        name = self.fresh("f")
        shape = r.randint(0, 5)
        if shape == 0:      # self tail call: becomes a loop
            self.nvars = 2
            body = self.int(d, {"i": "int", "acc": "int"})
            text = "(defun %s (i acc) (if (< i 1) acc (%s (- i 1) %s)))" % (name, name, body)
            spec = (name, ["small", "int"], "int")
        elif shape == 1:    # recursion that is not a tail call
            self.nvars = 1
            text = "(defun %s (i) (if (< i 1) %s (%s %s (%s (- i 1)))))" % (
                name, self.const(), r.choice(["+", "-"]), self.int(d, {"i": "int"}), name)
            spec = (name, ["small"], "int")
        elif shape == 2:    # builds a list with a self tail call
            self.nvars = 2
            body = self.int(d, {"i": "int", "acc": "list"})
            text = "(defun %s (i acc) (if (< i 1) acc (%s (- i 1) (cons %s acc))))" % (
                name, name, body)
            spec = (name, ["small", "list"], "list")
        else:
            kinds = [r.choice(["int", "list"]) for _ in range(r.randint(0, 5))]
            params = ["p%d" % i for i in range(len(kinds))]
            env = dict(zip(params, kinds))
            ret = r.choice(["int", "list"])
            self.nvars = len(kinds)
            body = self.int(d, env) if ret == "int" else self.list(d, env)
            if shape == 3:      # end in tail calls to earlier functions
                a, b = self.call(d, env, ret), self.call(d, env, ret)
                if a and b:
                    body = "(if %s %s (let ((%s %s)) %s))" % (
                        self.cond(d, env), a, self.fresh("u"), body, b)
            text = "(defun %s (%s) %s)" % (name, " ".join(params), body)
            spec = (name, kinds, ret)
        self.nvars = 0
        self.fns.append(spec)
        return text

    def program(self):
        r = self.r
        parts = [self.defun(r.randint(1, 3)) for _ in range(r.randint(1, 6))]
        self.nvars = 0
        items = [self.int(r.randint(2, 4), {}) if r.random() < 0.6
                 else self.list(r.randint(2, 4), {}) for _ in range(r.randint(1, 3))]
        parts.append("(list %s)" % "\n      ".join(items))
        return "\n".join(parts) + "\n"


def outcome(res, value):
    if res["timeout"]:
        return "timeout"
    if res["inv_fail"]:
        return "heap invariant violated"
    if res["ts_fail"]:
        return "a register held a pointer into the old space"
    if res["trapped"]:
        return "trap: %s" % run_tests.CAUSE_NAMES.get(res["cause"], "?")
    return value


def main():
    count = int(sys.argv[1]) if len(sys.argv) > 1 else 200
    seed = int(sys.argv[2]) if len(sys.argv) > 2 else 1
    rng = random.Random(seed)
    os.makedirs(run_tests.BUILD, exist_ok=True)
    path = os.path.join(run_tests.BUILD, "fuzz.lisp")
    ran = skipped = failed = small_oom = collected = timeouts = barriers = 0
    for n in range(count):
        text = Gen(rng).program()
        try:
            want = lispi.evaluate(text, MAX_STEPS)
        except lispc.CompileError:
            skipped += 1        # e.g. more live variables than registers
            continue
        except (RecursionError, lispi.TooLong):
            skipped += 1
            continue
        with open(path, "w") as f:
            f.write(text)
        ran += 1
        problems = []
        res, value = run_tests.simulate(path, {"CACHE": 0}, "fuzz", MAX_CYCLES)
        got = outcome(res, value)
        if got == "timeout":
            timeouts += 1
        elif got != want:
            problems.append("default heap: wanted %s, got %s" % (want, got))
        res, value = run_tests.simulate(path, {"AW": SMALL_AW, "CACHE": 0},
                                        "fuzz", MAX_CYCLES)
        got = outcome(res, value)
        collected += res["gc"] > 0
        barriers += res["barriers"]
        if got == "timeout":
            timeouts += 1
        elif got == "trap: oom":
            small_oom += 1
        elif got != want:
            problems.append("small heap: wanted %s, got %s" % (want, got))
        label, cfg = run_tests.CACHE_CONFIGS[n % len(run_tests.CACHE_CONFIGS)]
        other = [("collector stops the processor", {"CONCURRENT": 0}),
                 ("collecting all the time", {"GC_EAGER": 1})][n % 2]
        if (n // 4) % 2:
            cfg = dict(cfg, GC_EAGER=1)
            label += ", collecting all the time"
        for where, params in (
                ("small heap with caches (%s)" % label, dict(cfg, AW=SMALL_AW)),
                ("small heap, " + other[0], dict(other[1], AW=SMALL_AW, CACHE=0))):
            res2, value2 = run_tests.simulate(path, params, "fuzz", 40 * MAX_CYCLES)
            got2 = outcome(res2, value2)
            barriers += res2["barriers"]
            if got2 == "timeout":
                timeouts += 1
            elif got != "timeout":
                same = all(res2[k] == res[k] for k in run_tests.SAME_KEYS)
                if got2 != got or not same:
                    problems.append("%s: got %s, but %s in the plain small heap%s"
                                    % (where, got2, got,
                                       "" if same else "; counters differ"))
        res2, value2 = run_tests.simulate(path, {"CACHE": 0, "GC_EAGER": 1}, "fuzz",
                                          4 * MAX_CYCLES)
        got2 = outcome(res2, value2)
        barriers += res2["barriers"]
        if got2 == "timeout":
            timeouts += 1
        elif got2 != want:
            problems.append("default heap, collecting all the time: wanted %s, "
                            "got %s" % (want, got2))
        if problems:
            failed += 1
            keep = os.path.join(run_tests.BUILD, "fuzz_fail_%d_%d.lisp" % (seed, n))
            with open(keep, "w") as f:
                f.write(text)
            print("MISMATCH in program %d, saved as %s" % (n, os.path.relpath(keep)))
            for p in problems:
                print("    " + p)
    print("%d programs compared, %d mismatches (seed %d)" % (ran, failed, seed))
    print("%d skipped by the generator, %d simulator timeouts; in the small heap "
          "%d collected at least once and %d ran out of memory"
          % (skipped, timeouts, collected, small_oom))
    print("the read barrier redirected %d loaded pointers" % barriers)
    sys.exit(1 if failed else 0)


if __name__ == "__main__":
    main()
