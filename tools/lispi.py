#!/usr/bin/env python3
"""lispi: a reference interpreter for the Lisp that lispc compiles.

It evaluates the same expanded program the compiler generates code from, in
the most direct way possible, so that compiled programs can be checked
against it. It shares the reader and the macro expansion with lispc, and
nothing else.

Usage: lispi.py program.lisp
"""
import sys

import lispc
from lispc import NIL, PREDICATES, Sym, T

sys.setrecursionlimit(100000)


class Cons:
    __slots__ = ("car", "cdr")

    def __init__(self, car, cdr):
        self.car, self.cdr = car, cdr


class Function:
    def __init__(self, name):
        self.name = name


class Trap(Exception):
    """The program would stop the processor with this trap cause."""


class TooLong(Exception):
    """The step budget ran out."""


def wrap(n):
    """Fixnums are 60 bits and wrap, exactly as the hardware's do."""
    n &= (1 << 60) - 1
    return n - (1 << 60) if n >> 59 else n


def is_int(v):
    return isinstance(v, int)


def show(v):
    if v is None:
        return "nil"
    if isinstance(v, Cons):
        parts = []
        while isinstance(v, Cons):
            parts.append(show(v.car))
            v = v.cdr
        if v is not None:
            parts += [".", show(v)]
        return "(" + " ".join(parts) + ")"
    if isinstance(v, Function):
        return "#code"
    return str(v)


class Interpreter:
    def __init__(self, text, max_steps=None):
        self.comp = lispc.Compiler()
        self.comp.compile(text)
        self.steps_left = max_steps

    def run(self):
        value = None
        for form in self.comp.main_forms:
            value = self.ev(form, [{}])
        return value

    def lookup(self, env, var):
        for scope in reversed(env):
            if var in scope:
                return scope
        raise KeyError(var)

    def ev(self, e, env):
        # A loop rather than plain recursion, so that calls in tail position
        # do not grow the Python stack; compiled code has the same property.
        while True:
            if self.steps_left is not None:
                self.steps_left -= 1
                if self.steps_left < 0:
                    raise TooLong()
            if isinstance(e, Sym):
                if e == NIL:
                    return None
                if e == T:
                    return T
                return self.lookup(env, e)[e]
            if isinstance(e, int):
                return e
            h = e[0]
            if h == "quote":
                return e[1]
            if h == "function":
                return Function(e[1])
            if h == "if":
                e = e[2] if self.ev(e[1], env) is not None else e[3]
                continue
            if h == "progn":
                if len(e) == 1:
                    return None
                for sub in e[1:-1]:
                    self.ev(sub, env)
                e = e[-1]
                continue
            if h == "let":
                scope = {var: self.ev(init, env) for var, init in e[1]}
                env = env + [scope]
                e = e[2]
                continue
            if h == "setq":
                value = self.ev(e[2], env)
                self.lookup(env, e[1])[e[1]] = value
                return value
            if h == "while":
                while self.ev(e[1], env) is not None:
                    for sub in e[2:]:
                        self.ev(sub, env)
                return None
            if h == "and":
                value = T
                for sub in e[1:]:
                    value = self.ev(sub, env)
                    if value is None:
                        return None
                return value
            if h == "or":
                for sub in e[1:]:
                    value = self.ev(sub, env)
                    if value is not None:
                        return value
                return None
            args = [self.ev(sub, env) for sub in e[1:]]
            if h in lispc.PRIMS:
                value = self.prim(h, args)
                if h in PREDICATES:
                    return T if value else None
                return value
            if h == "funcall":
                if not isinstance(args[0], Function):
                    raise Trap("jump")
                h, args = args[0].name, args[1:]
            env = [dict(zip(self.comp.functions[h][1], args))]
            e = self.comp.bodies[h]

    def prim(self, h, a):
        if h in ("+", "-", "*", "<", ">", "<=", ">="):
            if not (is_int(a[0]) and is_int(a[1])):
                raise Trap("type")
            if h == "+":
                return wrap(a[0] + a[1])
            if h == "-":
                return wrap(a[0] - a[1])
            if h == "*":
                return wrap(a[0] * a[1])
            return {"<": a[0] < a[1], ">": a[0] > a[1],
                    "<=": a[0] <= a[1], ">=": a[0] >= a[1]}[h]
        if h in ("=", "eq"):
            x, y = a
            if is_int(x) and is_int(y):
                return x == y
            if isinstance(x, Function) and isinstance(y, Function):
                return x.name == y.name
            if isinstance(x, Sym) and isinstance(y, Sym):
                return str(x) == str(y)
            return x is y
        if h == "null":
            return a[0] is None
        if h == "consp":
            return isinstance(a[0], Cons)
        if h == "atom":
            return not isinstance(a[0], Cons)
        if h == "numberp":
            return is_int(a[0])
        if h == "cons":
            return Cons(a[0], a[1])
        if h in ("car", "cdr"):
            if a[0] is None:
                return None
            if not isinstance(a[0], Cons):
                raise Trap("type")
            return a[0].car if h == "car" else a[0].cdr
        if h in ("rplaca", "rplacd"):
            if not isinstance(a[0], Cons):
                raise Trap("type")
            if h == "rplaca":
                a[0].car = a[1]
            else:
                a[0].cdr = a[1]
            return a[0]
        raise AssertionError(h)


def evaluate(text, max_steps=None):
    """Returns the printed value, or 'trap: <cause>'."""
    try:
        return show(Interpreter(text, max_steps).run())
    except Trap as t:
        return "trap: %s" % t


def main():
    if len(sys.argv) != 2:
        sys.exit(__doc__)
    try:
        with open(sys.argv[1]) as f:
            print(evaluate(f.read()))
    except lispc.CompileError as e:
        sys.exit("%s: %s" % (sys.argv[1], e))


if __name__ == "__main__":
    main()
