#!/usr/bin/env python3
"""lispc: compile a small Lisp to cons64 assembly.

Usage: lispc.py [--kernel|--user] program.lisp program.s

The language is described in docs/LISP.md. In brief: integers, symbols and
lists; defun; if, cond, when, unless, and, or; let, let*, setq; while,
dotimes; quote; funcall with #'name. No closures, strings or global
variables yet.

Code generation, in one paragraph: the value of every expression lands in
r1. Arguments travel in r1..r6. Parameters and let variables live in r7..r13,
which a function saves on entry and restores on exit. The stack is a list in
sp, so a saved register costs one cons cell. Calls in tail position become
jumps, and a function that calls itself in tail position becomes a loop that
allocates nothing.

There are three modes. The default compiles a whole program for the bare
machine. --kernel compiles code for the secure world: every cell it makes,
its stack included, is a secure cell, and it can use the secure world's
instructions. --user compiles a program for the normal world under the
operating system: it can ask the kernel for things with (syscall n a b) and
ends by handing its value to the kernel. tools/osbuild.py puts one kernel
and several programs together.
"""
import re
import sys


class CompileError(Exception):
    pass


class Sym(str):
    """A Lisp symbol, as distinct from a Python int."""
    __slots__ = ()


NIL = Sym("nil")
T = Sym("t")

ARGS = ["r1", "r2", "r3", "r4", "r5", "r6"]
HOME = ["r7", "r8", "r9", "r10", "r11", "r12", "r13"]

# Primitives that map straight onto instructions, with their arity.
PRIMS = {
    "<": 2, ">": 2, "<=": 2, ">=": 2, "=": 2, "eq": 2,
    "null": 1, "consp": 1, "atom": 1, "numberp": 1,
    "cons": 2, "car": 1, "cdr": 1, "rplaca": 2, "rplacd": 2,
    "+": 2, "-": 2, "*": 2,
}
PREDICATES = {"<", ">", "<=", ">=", "=", "eq", "null", "consp", "atom", "numberp",
              "securep"}
# Primitives that only some modes have. (securep x) is true of a pointer to
# a secure cell. The first argument of user-reg and set-user-reg is a
# register number written in the program, 1 to 15.
KERNEL_PRIMS = {"securep": 1, "user-reg": 1, "set-user-reg": 2, "kstate": 0,
                "set-kstate": 1, "set-timer": 1, "out": 1, "halt": 1}
USER_PRIMS = {"securep": 1, "syscall": 3}
MODES = {"bare": {}, "kernel": KERNEL_PRIMS, "user": USER_PRIMS}
ALIASES = {"not": "null", "first": "car", "rest": "cdr", "second": "cadr",
           "third": "caddr", "integerp": "numberp", "eql": "eq"}
SPECIAL = {"quote", "function", "if", "progn", "let", "let*", "setq", "while",
           "dotimes", "when", "unless", "cond", "and", "or", "list", "1+", "1-",
           "zerop", "funcall", "defun"}

EPILOGUE = object()   # placeholder, expanded once a function's frame is known


# ---------------------------------------------------------------- reader

def read_all(text):
    tokens = [m.group(1)
              for m in re.finditer(r"\s+|;[^\n]*|(#'|[()']|[^\s()';]+)", text)
              if m.group(1)]
    pos = [0]

    def read():
        if pos[0] >= len(tokens):
            raise CompileError("unexpected end of input")
        tok = tokens[pos[0]]
        pos[0] += 1
        if tok == "(":
            out = []
            while True:
                if pos[0] >= len(tokens):
                    raise CompileError("missing ')'")
                if tokens[pos[0]] == ")":
                    pos[0] += 1
                    break
                out.append(read())
            return out if out else NIL
        if tok == ")":
            raise CompileError("unexpected ')'")
        if tok == "'":
            return [Sym("quote"), read()]
        if tok == "#'":
            return [Sym("function"), read()]
        if re.fullmatch(r"[+-]?\d+", tok):
            return int(tok)
        return Sym(tok.lower())

    forms = []
    while pos[0] < len(tokens):
        forms.append(read())
    return forms


def show(e):
    if isinstance(e, list):
        return "(" + " ".join(show(x) for x in e) + ")"
    return str(e)


# ---------------------------------------------------------------- compiler

class Compiler:
    def __init__(self, mode="bare", symbols=None):
        if mode not in MODES:
            raise CompileError("unknown mode %s" % mode)
        self.mode = mode
        self.prims = dict(PRIMS, **MODES[mode])
        self.push = "spush" if mode == "kernel" else "push"
        self.externs = []          # labels this unit calls but does not define
        self.functions = {}        # name -> (label, parameter list)
        # symbol name -> id; several units share one table so that a symbol
        # means the same thing in all of them
        self.symbols = symbols if symbols is not None else {"t": 1}
        self.symbols.setdefault("t", 1)
        self.nlabels = 0
        self.ngensyms = 0
        self.main_forms = []       # expanded top-level forms, in order
        self.bodies = {}           # name -> expanded function body

    def new_label(self):
        self.nlabels += 1
        return "L%d" % self.nlabels

    def gensym(self):
        self.ngensyms += 1
        return Sym("#g%d" % self.ngensyms)   # '#' cannot appear in a read symbol

    def intern(self, name):
        if name not in self.symbols:
            self.symbols[name] = len(self.symbols) + 1
        return self.symbols[name]

    # ---- expansion: rewrite the surface language into a few core forms ----

    def quoted(self, d):
        if isinstance(d, int):
            return d
        if isinstance(d, Sym):
            return d if d in (NIL, T) else [Sym("quote"), d]
        return [Sym("cons"), self.quoted(d[0]), self.quoted(d[1:] or NIL)]

    def expand(self, e):
        if not isinstance(e, list):
            return e
        head = e[0]
        if not isinstance(head, Sym):
            raise CompileError("cannot call %s in %s" % (show(head), show(e)))
        h = Sym(ALIASES.get(head, head))
        a = e[1:]
        X = self.expand

        def need(lo, hi=None):
            hi = lo if hi is None else hi
            if not lo <= len(a) <= hi:
                raise CompileError("wrong number of arguments in %s" % show(e))

        def body(forms):
            return [Sym("progn")] + [X(f) for f in forms]

        if h == "quote":
            need(1)
            return self.quoted(a[0])
        if h == "function":
            need(1)
            if a[0] not in self.functions:
                raise CompileError("undefined function %s" % show(a[0]))
            return [h, a[0]]
        if h == "if":
            need(2, 3)
            return [h, X(a[0]), X(a[1]), X(a[2]) if len(a) == 3 else NIL]
        if h == "progn":
            return body(a)
        if h in ("let", "let*"):
            if not a:
                raise CompileError("malformed %s" % show(e))
            raw = [] if a[0] == NIL else a[0]
            binds = []
            for b in raw:
                if isinstance(b, Sym):
                    b = [b, NIL]
                if not (isinstance(b, list) and len(b) == 2 and isinstance(b[0], Sym)):
                    raise CompileError("bad binding in %s" % show(e))
                binds.append(b)
            if h == "let*" and len(binds) > 1:
                inner = [Sym("let*"), binds[1:]] + a[1:]
                return X([Sym("let"), [binds[0]], inner])
            names = [b[0] for b in binds]
            if len(set(names)) != len(names) or NIL in names or T in names:
                raise CompileError("bad variable names in %s" % show(e))
            return [Sym("let"), [[b[0], X(b[1])] for b in binds], body(a[1:])]
        if h == "setq":
            need(2)
            if not isinstance(a[0], Sym):
                raise CompileError("bad setq %s" % show(e))
            return [h, a[0], X(a[1])]
        if h == "while":
            need(1, 10 ** 6)
            return [h, X(a[0])] + [X(f) for f in a[1:]]
        if h == "dotimes":
            if not (a and isinstance(a[0], list) and len(a[0]) == 2
                    and isinstance(a[0][0], Sym)):
                raise CompileError("malformed %s" % show(e))
            var, count = a[0]
            lim = self.gensym()
            step = [Sym("setq"), var, [Sym("+"), var, 1]]
            loop = [Sym("while"), [Sym("<"), var, lim]] + a[1:] + [step]
            return X([Sym("let"), [[var, 0], [lim, count]], loop, NIL])
        if h == "when":
            need(1, 10 ** 6)
            return X([Sym("if"), a[0], [Sym("progn")] + a[1:], NIL])
        if h == "unless":
            need(1, 10 ** 6)
            return X([Sym("if"), a[0], NIL, [Sym("progn")] + a[1:]])
        if h == "cond":
            if not a:
                return NIL
            clause, rest = a[0], [Sym("cond")] + a[1:]
            if not isinstance(clause, list):
                raise CompileError("bad cond clause in %s" % show(e))
            if clause[0] == T:
                return X([Sym("progn")] + clause[1:]) if len(clause) > 1 else T
            if len(clause) == 1:
                return X([Sym("or"), clause[0], rest])
            return X([Sym("if"), clause[0], [Sym("progn")] + clause[1:], rest])
        if h in ("and", "or"):
            if not a:
                return T if h == "and" else NIL
            if len(a) == 1:
                return X(a[0])
            return [h] + [X(f) for f in a]
        if h == "list":
            if not a:
                return NIL
            return X([Sym("cons"), a[0], [Sym("list")] + a[1:]])
        if h in ("1+", "1-"):
            need(1)
            return X([Sym(h[1]), a[0], 1])
        if h == "zerop":
            need(1)
            return X([Sym("="), a[0], 0])
        m = re.fullmatch(r"c([ad]{2,4})r", h)
        if m:
            need(1)
            out = a[0]
            for letter in reversed(m.group(1)):
                out = [Sym("c%sr" % letter), out]
            return X(out)
        if h in ("+", "*"):
            if not a:
                return 0 if h == "+" else 1
            out = a[0]
            for nxt in a[1:]:
                out = [h, out, nxt]
            return X(out) if len(a) == 1 else [h, X(out[1]), X(out[2])]
        if h == "-":
            need(1, 10 ** 6)
            if len(a) == 1:
                return [h, 0, X(a[0])]
            out = a[0]
            for nxt in a[1:]:
                out = [h, out, nxt]
            return [h, X(out[1]), X(out[2])]
        if h in ("user-reg", "set-user-reg") and h in self.prims:
            need(self.prims[h])
            if not isinstance(a[0], int) or not 1 <= a[0] <= 15:
                raise CompileError("%s needs a register number 1..15: %s"
                                   % (h, show(e)))
            return [h, a[0]] + [X(f) for f in a[1:]]
        if h in self.prims:
            need(self.prims[h])
            return [h] + [X(f) for f in a]
        if h == "funcall":
            need(1, 6)
            return [h] + [X(f) for f in a]
        if h == "defun":
            raise CompileError("defun is only allowed at top level")
        if h not in self.functions:
            raise CompileError("undefined function %s in %s" % (h, show(e)))
        if len(a) != len(self.functions[h][1]):
            raise CompileError("%s takes %d argument(s): %s"
                               % (h, len(self.functions[h][1]), show(e)))
        return [h] + [X(f) for f in a]

    # ---- whole program ----

    def compile(self, text, source="<input>"):
        forms = read_all(text)
        defuns, main = [], []
        taken = set()
        for f in forms:
            if isinstance(f, list) and f[0] in ("defun", "extern"):
                # (extern name (params)) declares a function written in
                # assembly elsewhere, with the usual calling convention.
                if (len(f) < 3 or not isinstance(f[1], Sym)
                        or (f[0] == "extern" and len(f) != 3)):
                    raise CompileError("malformed %s" % show(f))
                name = f[1]
                params = [] if f[2] == NIL else f[2]
                if name in self.functions:
                    raise CompileError("function %s defined twice" % name)
                if name in self.prims or name in SPECIAL or name in ALIASES:
                    raise CompileError("cannot redefine built-in %s" % name)
                if (not isinstance(params, list)
                        or not all(isinstance(p, Sym) for p in params)
                        or len(set(params)) != len(params)
                        or NIL in params or T in params):
                    raise CompileError("bad parameter list in %s" % show(f[:3]))
                if len(params) > len(ARGS):
                    raise CompileError("%s: at most %d parameters" % (name, len(ARGS)))
                label = "f_" + re.sub(r"[^a-z0-9_]", "_", name)
                while label in taken:
                    label += "_"
                taken.add(label)
                self.functions[name] = (label, params)
                if f[0] == "extern":
                    self.externs.append(label)
                else:
                    defuns.append(f)
            else:
                main.append(f)

        out = ["; compiled by lispc from %s" % source]
        fn = FnCompiler(self, None, [])
        for f in main:
            self.main_forms.append(self.expand(f))
            fn.expr(self.main_forms[-1])
        out += fn.finish()
        for f in defuns:
            fn = FnCompiler(self, f[1], self.functions[f[1]][1])
            try:
                self.bodies[f[1]] = self.expand([Sym("progn")] + f[3:])
                fn.tail(self.bodies[f[1]])
            except CompileError as err:
                raise CompileError("in %s: %s" % (f[1], err))
            out.append("")
            out += fn.finish()
        if len(self.symbols) > 1:
            names = sorted(self.symbols.items(), key=lambda kv: kv[1])
            out.insert(1, "; symbols: " + " ".join("%s=%d" % kv for kv in names))
        return "\n".join(out) + "\n"


def assigned_vars(e, acc):
    """Names that are the target of a setq anywhere in an expanded form."""
    if isinstance(e, list):
        if e[0] == "quote":
            return acc
        if e[0] == "setq":
            acc.add(e[1])
        for sub in e[1:]:
            if isinstance(sub, list):
                if e[0] == "let" and sub is e[1]:
                    for _, init in sub:
                        assigned_vars(init, acc)
                else:
                    assigned_vars(sub, acc)
    return acc


class FnCompiler:
    """Generates code for one function, or for the top-level program."""

    def __init__(self, comp, name, params):
        self.c = comp
        self.name = name                 # None for the top-level program
        self.params = params
        self.lines = []
        self.scopes = [{}]
        self.nhome = 0
        self.maxhome = 0
        self.makes_call = False          # contains a call that needs lr saved
        self.loops = False               # contains a self tail call
        self.hold_depth = 0
        self.assigned = None
        self.callfree = {}
        for p in params:
            self.scopes[0][p] = self.alloc_home()
        if name is not None:
            self.label = comp.functions[name][0]
            self.body_label = self.label + "_body"

    # ---- small helpers ----

    def emit(self, text):
        self.lines.append("    " + text)

    def place(self, label):
        self.lines.append(label + ":")

    def mov(self, dst, src):
        if dst != src:
            self.emit("mov %s, %s" % (dst, src))

    def alloc_home(self):
        if self.nhome >= len(HOME):
            raise CompileError("more than %d variables live at once" % len(HOME))
        reg = HOME[self.nhome]
        self.nhome += 1
        self.maxhome = max(self.maxhome, self.nhome)
        return reg

    def lookup(self, var):
        for scope in reversed(self.scopes):
            if var in scope:
                return scope[var]
        raise CompileError("unbound variable %s" % var)

    def load_const(self, reg, n):
        if not -(1 << 59) <= n < (1 << 59):
            raise CompileError("integer %d does not fit in 60 bits" % n)
        if -(1 << 17) <= n < (1 << 17):
            self.emit("li %s, %d" % (reg, n))
            return
        # Build wide constants 13 bits at a time; doubling is the shift.
        self.load_const(reg, n >> 13)
        for _ in range(13):
            self.emit("add %s, %s, %s" % (reg, reg, reg))
        if n & 8191:
            self.emit("addi %s, %s, %d" % (reg, reg, n & 8191))

    def note_assigned(self, e):
        if self.assigned is None:
            self.assigned = set()
        assigned_vars(e, self.assigned)

    # ---- operands ----

    def simple(self, e):
        """True if e can be produced in any register with no side effects and
        without disturbing other registers, at any later point."""
        if isinstance(e, int):
            return True
        if isinstance(e, Sym):
            return e in (NIL, T) or e not in self.assigned
        return e[0] in ("quote", "function")

    def materialize(self, e, reg):
        if isinstance(e, int):
            self.load_const(reg, e)
        elif e == NIL:
            self.mov(reg, "r0")
        elif e == T:
            self.emit("lsym %s, 1" % reg)
        elif isinstance(e, Sym):
            self.mov(reg, self.lookup(e))
        elif e[0] == "quote":
            self.emit("lsym %s, %d    ; '%s" % (reg, self.c.intern(e[1]), e[1]))
        else:
            self.emit("lcode %s, %s" % (reg, self.c.functions[e[1]][0]))

    def call_free(self, e):
        if not isinstance(e, list):
            return True
        key = id(e)
        if key not in self.callfree:
            h = e[0]
            if h in ("quote", "function"):
                r = True
            elif h == "let":
                r = all(self.call_free(i) for _, i in e[1]) and self.call_free(e[2])
            elif h in self.c.prims or h in ("if", "progn", "setq", "while", "and", "or"):
                r = all(self.call_free(x) for x in e[1:])
            else:
                r = False
            self.callfree[key] = r
        return self.callfree[key]

    def operands(self, exprs, targets, allow_home=True):
        """Evaluate exprs left to right and return the registers holding
        them. With allow_home, a variable is returned in its own register
        instead of being copied to its target."""
        hard = [i for i, e in enumerate(exprs) if not self.simple(e)]
        where = {}
        nheld = 0
        for n, i in enumerate(hard):
            self.expr(exprs[i])
            if n == len(hard) - 1:
                break
            # Keep this value while the rest are computed: in a spare
            # register if nothing later can make a call, else on the stack.
            spare = 6 - self.hold_depth
            if (spare > max(len(targets), 2)
                    and all(self.call_free(exprs[j]) for j in hard[n + 1:])):
                where[i] = "r%d" % spare
                self.mov(where[i], "r1")
                self.hold_depth += 1
                nheld += 1
            else:
                where[i] = None
                self.emit("%s r1" % self.c.push)
        self.hold_depth -= nheld
        if hard:
            self.mov(targets[hard[-1]], "r1")
            for i in reversed(hard[:-1]):
                if where[i] is None:
                    self.emit("pop %s" % targets[i])
                else:
                    self.mov(targets[i], where[i])
        regs = list(targets)
        for i, e in enumerate(exprs):
            if i in hard:
                continue
            if allow_home and e == NIL:
                regs[i] = "r0"
            elif allow_home and isinstance(e, Sym) and e != T:
                regs[i] = self.lookup(e)
            else:
                self.materialize(e, targets[i])
        return regs

    # ---- conditions ----

    def branch_if(self, e, label, sense):
        """Jump to label if e is true (sense) or false (not sense)."""
        if isinstance(e, list):
            h = e[0]
            if h in ("consp", "atom") and self.c.mode == "kernel":
                # The kernel handles both kinds of cell.
                (r,) = self.operands([e[1]], ["r1"])
                if sense == (h == "consp"):
                    self.emit("btag %s, cons, %s" % (r, label))
                    self.emit("btag %s, scons, %s" % (r, label))
                else:
                    skip = self.c.new_label()
                    self.emit("btag %s, cons, %s" % (r, skip))
                    self.emit("bntag %s, scons, %s" % (r, label))
                    self.place(skip)
                return
            if h in ("null", "consp", "atom", "numberp", "securep"):
                (r,) = self.operands([e[1]], ["r1"])
                tag = {"null": "nil", "numberp": "fixnum",
                       "securep": "scons"}.get(h, "cons")
                hit = sense if h != "atom" else not sense
                self.emit("%s %s, %s, %s" % ("btag" if hit else "bntag", r, tag, label))
                return
            if h in ("eq", "="):
                ra, rb = self.operands(e[1:], ["r1", "r2"])
                self.emit("%s %s, %s, %s" % ("beq" if sense else "bne", ra, rb, label))
                return
            if h in ("<", ">", "<=", ">="):
                ra, rb = self.operands(e[1:], ["r1", "r2"])
                if h in (">", "<="):
                    ra, rb = rb, ra
                if sense == (h in ("<", ">")):
                    self.emit("blt %s, %s, %s" % (ra, rb, label))
                else:
                    skip = self.c.new_label()
                    self.emit("blt %s, %s, %s" % (ra, rb, skip))
                    self.emit("jmp %s" % label)
                    self.place(skip)
                return
            if h in ("and", "or"):
                # Short circuit: 'and' leaves early on false, 'or' on true.
                early = (h == "or")
                if sense == early:
                    for sub in e[1:]:
                        self.branch_if(sub, label, sense)
                else:
                    skip = self.c.new_label()
                    for sub in e[1:-1]:
                        self.branch_if(sub, skip, early)
                    self.branch_if(e[-1], label, sense)
                    self.place(skip)
                return
        self.expr(e)
        self.emit("%s r1, nil, %s" % ("bntag" if sense else "btag", label))

    # ---- expressions: value ends up in r1 ----

    def expr(self, e):
        if self.assigned is None or isinstance(e, list):
            self.note_assigned(e)
        if not isinstance(e, list):
            self.materialize(e, "r1")
            return
        h = e[0]
        if h in ("quote", "function"):
            self.materialize(e, "r1")
        elif h == "if":
            other, end = self.c.new_label(), self.c.new_label()
            self.branch_if(e[1], other, False)
            self.expr(e[2])
            self.emit("jmp %s" % end)
            self.place(other)
            self.expr(e[3])
            self.place(end)
        elif h == "progn":
            if len(e) == 1:
                self.mov("r1", "r0")
            for sub in e[1:]:
                self.expr(sub)
        elif h == "let":
            self.bind(e[1])
            self.expr(e[2])
            self.unbind()
        elif h == "setq":
            self.expr(e[2])
            self.mov(self.lookup(e[1]), "r1")
        elif h == "while":
            top, end = self.c.new_label(), self.c.new_label()
            self.place(top)
            self.branch_if(e[1], end, False)
            for sub in e[2:]:
                self.expr(sub)
            self.emit("jmp %s" % top)
            self.place(end)
            self.mov("r1", "r0")
        elif h in ("and", "or"):
            end = self.c.new_label()
            for sub in e[1:-1]:
                self.expr(sub)
                self.emit("%s r1, nil, %s" % ("btag" if h == "and" else "bntag", end))
            self.expr(e[-1])
            self.place(end)
        elif h in PREDICATES:
            yes, end = self.c.new_label(), self.c.new_label()
            self.branch_if(e, yes, True)
            self.mov("r1", "r0")
            self.emit("jmp %s" % end)
            self.place(yes)
            self.emit("lsym r1, 1")
            self.place(end)
        elif h in ("+", "-", "*"):
            self.arith(h, e[1], e[2])
        elif h == "cons":
            ra, rb = self.operands(e[1:], ["r1", "r2"])
            self.emit("%s r1, %s, %s"
                      % ("scons" if self.c.mode == "kernel" else "cons", ra, rb))
        elif h == "user-reg":
            self.emit("getu r1, r%d" % e[1])
        elif h == "set-user-reg":
            (ra,) = self.operands(e[2:], ["r1"])
            self.emit("setu r%d, %s" % (e[1], ra))
            self.mov("r1", ra)
        elif h == "kstate":
            self.emit("mfs r1, kstate")
        elif h in ("set-kstate", "set-timer"):
            (ra,) = self.operands(e[1:], ["r1"])
            self.emit("mts %s, %s" % (h[4:], ra))
            self.mov("r1", ra)
        elif h == "out":
            (ra,) = self.operands(e[1:], ["r1"])
            self.emit("out %s" % ra)
            self.mov("r1", ra)
        elif h == "halt":
            self.operands(e[1:], ["r1"], allow_home=False)
            self.emit("halt")
        elif h == "syscall":
            # The kernel changes r1 and nothing else the program can see.
            self.operands(e[1:], ["r1", "r2", "r3"], allow_home=False)
            self.emit("svc")
        elif h in ("car", "cdr"):
            (ra,) = self.operands(e[1:], ["r1"])
            self.emit("%s r1, %s" % (h, ra))
        elif h in ("rplaca", "rplacd"):
            ra, rb = self.operands(e[1:], ["r1", "r2"])
            self.emit("%s %s, %s" % ("setcar" if h == "rplaca" else "setcdr", ra, rb))
            self.mov("r1", ra)
        elif h == "funcall":
            rf = self.funcall_operands(e)
            back = self.c.new_label()
            self.emit("lcode lr, %s" % back)
            self.emit("jr %s" % rf)
            self.place(back)
            self.makes_call = True
        else:
            self.operands(e[1:], ARGS[:len(e) - 1], allow_home=False)
            self.emit("call %s" % self.c.functions[h][0])
            self.makes_call = True

    def arith(self, op, a, b):
        if op == "+" and isinstance(a, int) and not isinstance(b, int):
            a, b = b, a
        if op in "+-" and isinstance(b, int):
            k = b if op == "+" else -b
            if -8192 <= k <= 8191:
                (ra,) = self.operands([a], ["r1"])
                self.emit("addi r1, %s, %d" % (ra, k))
                return
        ra, rb = self.operands([a, b], ["r1", "r2"])
        self.emit("%s r1, %s, %s" % ({"+": "add", "-": "sub", "*": "mul"}[op], ra, rb))

    def funcall_operands(self, e):
        # The function is evaluated first, like any other operand, and parked
        # in the register just above the arguments.
        n = len(e) - 2
        self.operands(e[1:], [ARGS[n]] + ARGS[:n], allow_home=False)
        return ARGS[n]

    def bind(self, bindings):
        # Initial values see the outer variables only (parallel let).
        scope = {}
        for var, init in bindings:
            self.note_assigned(init)
            if self.simple(init):
                reg = self.alloc_home()
                self.materialize(init, reg)
            else:
                self.expr(init)
                reg = self.alloc_home()
                self.mov(reg, "r1")
            scope[var] = reg
        self.scopes.append(scope)

    def unbind(self):
        self.nhome -= len(self.scopes.pop())

    # ---- tail position: compute the value and leave the function ----

    def tail(self, e):
        self.note_assigned(e)
        h = e[0] if isinstance(e, list) else None
        if h == "if":
            other = self.c.new_label()
            self.branch_if(e[1], other, False)
            self.tail(e[2])
            self.place(other)
            self.tail(e[3])
        elif h == "progn" and len(e) > 1:
            for sub in e[1:-1]:
                self.expr(sub)
            self.tail(e[-1])
        elif h == "let":
            self.bind(e[1])
            self.tail(e[2])
            self.unbind()
        elif h == "funcall":
            rf = self.funcall_operands(e)
            self.lines.append(EPILOGUE)
            self.emit("jr %s" % rf)
        elif h == self.name:
            # Self tail call: overwrite the parameters and loop.
            n = len(self.params)
            self.operands(e[1:], ARGS[:n], allow_home=False)
            for i in range(n):
                self.mov(HOME[i], ARGS[i])
            self.emit("jmp %s" % self.body_label)
            self.loops = True
        elif h in self.c.functions:
            self.operands(e[1:], ARGS[:len(e) - 1], allow_home=False)
            self.lines.append(EPILOGUE)
            self.emit("jmp %s" % self.c.functions[h][0])
        else:
            self.expr(e)
            self.lines.append(EPILOGUE)
            self.emit("ret")

    # ---- assembly ----

    def finish(self):
        if self.name is None:
            end = {"bare": ["    halt"],
                   # the kernel's start-up code ends the way every visit to
                   # the kernel does: tools/osbuild.py supplies kernel_exit
                   "kernel": ["    jmp kernel_exit"],
                   # a program ends by giving its value to the kernel
                   "user": ["    mov r2, r1", "    li r1, 0", "    svc", "    halt"],
                   }[self.c.mode]
            return ["main:"] + self.lines + end
        saved = HOME[:self.maxhome]
        out = ["%s:    ; (%s %s)" % (self.label, self.name, " ".join(self.params))]
        if self.makes_call:
            out.append("    %s lr" % self.c.push)
        out += ["    %s %s" % (self.c.push, r) for r in saved]
        out += ["    mov %s, %s" % (HOME[i], ARGS[i]) for i in range(len(self.params))]
        if self.loops:
            out.append(self.body_label + ":")
        leave = ["    pop %s" % r for r in reversed(saved)]
        if self.makes_call:
            leave.append("    pop lr")
        for line in self.lines:
            if line is EPILOGUE:
                out += leave
            else:
                out.append(line)
        return out


def compile_text(text, source="<input>", mode="bare", symbols=None):
    """Returns (assembly text, {symbol name: id})."""
    comp = Compiler(mode, symbols)
    return comp.compile(text, source), comp.symbols


def main():
    args = sys.argv[1:]
    mode = "bare"
    if args and args[0] in ("--kernel", "--user"):
        mode = args.pop(0)[2:]
    if len(args) != 2:
        sys.exit(__doc__)
    try:
        with open(args[0]) as f:
            asm_text, _ = compile_text(f.read(), args[0], mode)
    except CompileError as e:
        sys.exit("%s: %s" % (args[0], e))
    with open(args[1], "w") as f:
        f.write(asm_text)


if __name__ == "__main__":
    main()
