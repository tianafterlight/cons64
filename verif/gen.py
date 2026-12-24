"""Random programs at the instruction level.

A program here is a whole system: a small kernel in the secure world and
blocks of code for the normal world, for one processor or several, as
assembly text for tools/asm.py. Nothing about it is meant to be useful. It
is meant to reach every instruction in both worlds with every kind of
operand, every fault, every way in and out of the kernel, and to keep the
heap busy enough that the collector is at work while it happens.

Shape of a program for one processor:

    0:  jmp boot
    1:  jmp vector               the only way into the secure world
    boot:    set SECLIMIT, RESERVE, TIMER; random secure-world code; eret
    vector:  random secure-world code, then by cause:
               SVC or timer -> back to where the program was (eret)
               a fault      -> on to the next block; after the last, `done`
    done:    how the run ends: HALT, a fault in the secure world, or a wait
             that nothing will end
    user:    block 0, block 1, ...   normal-world code, mostly forward
             branches, loops with a counter

Most instructions are chosen so that their operands have the tags they
need: the generator keeps track of what it knows about each register and
forgets it at every label. The rest are chosen blind, or are deliberately
wrong, so that faults happen in the middle of everything else. How often is
one of the things each program draws at random, with its size, its timer and
the mix of instructions.

With several processors each has its own kernel and its own blocks, all in
one image. They share the heap and the collector but never a cell: the
reference model follows each processor separately, which it can only do if
what one does to memory cannot be seen by another. Interaction through
cells is left to the hand-written tests (mp_lock, mp_shared and the
kernel's). The processors do interrupt each other with KICK and sleep with
WAIT.
"""
import random

TAGS = ["fixnum", "cons", "nil", "symbol", "code", "scons"]
READABLE = ["epc", "cause", "kstate", "timer", "seclimit", "reserve", "ulive",
            "cpu", "ncpu"]
COUNTER = 12          # loop counter of either world; never a random target
ZERO = 11             # scratch for the loop test; never a random target
KSTEP = 13            # the kernel's count of faults; secure world
KTICK = 10            # its count of entries since the last fault
VOLATILE = (1, 2)     # normal-world registers the kernel may change
BOX = 3               # normal-world register for a secure pointer from the kernel

PROFILES = {
    #            arith list branch kernel misc
    "uniform":  (3, 3, 3, 3, 2),
    "lists":    (1, 7, 2, 2, 1),
    "arith":    (7, 1, 3, 1, 1),
    "branchy":  (2, 2, 7, 1, 1),
    "kernel":   (1, 2, 1, 8, 1),
}
# How the kernel ends the run. A fault in the secure world stops the machine,
# so each program can try only one, and the kinds with many variants (which
# instruction, which wrong tag) are listed more often.
ENDINGS = (["halt"] * 3 + ["halt-gc"] + ["type"] * 4 + ["jump"] * 2 + ["mts-type"] * 5 +
           ["illegal-zero", "illegal-high", "svc", "mfs-bad", "mts-bad", "prot", "oom",
            "sleep"])
NOT_A_CELL = ["fixnum", "symbol", "code"]


class Knobs:
    """What one program draws at random before it is written."""

    def __init__(self, rng, aw, ncpu, style=None):
        self.cells = 1 << (aw - 2)
        self.profile = rng.choice(list(PROFILES))
        self.blocks = rng.randint(4, 12)
        self.block_len = rng.choice([10, 20, 40, 80])
        self.risk_user = rng.choice([0.0, 0.02, 0.05, 0.1, 0.3])
        self.risk_kernel = rng.choice([0.0] * 8 + [0.01, 0.03])
        self.timer = rng.choice(["off", "off", "one", "short", "short", "long"])
        self.reserve = rng.choice([0, 0, 2, 8, self.cells // 2, self.cells])
        self.hog_user = rng.random() < 0.25
        self.hog_kernel = rng.random() < 0.08
        self.ending = rng.choice(ENDINGS)
        self.kernel_work = rng.choice([0, 2, 5])
        self.secure_len = rng.choice([0, 0, 15, 40, 100])
        self.box = rng.random() < 0.75
        self.seclimit = rng.choice(["user"] * 18 + ["never", "low"])
        self.clear_on_fault = rng.random() < 0.6
        if style == "brief":
            # Hardly any program, then one of the faults that stop the
            # machine. There are some sixty of those to get through (which
            # instruction, which wrong tag) and a run can only try one.
            self.blocks, self.block_len, self.secure_len = 1, 2, rng.choice([0, 4])
            self.kernel_work, self.risk_kernel = 0, 0.0
            self.hog_user = self.hog_kernel = False
            self.seclimit = "user"
            self.ending = rng.choice(["type"] * 5 + ["mts-type"] * 5 + ["jump"])
        if ncpu > 1:
            # A processor that stops the machine early leaves the others
            # untested, so most endings here are a sleep.
            self.seclimit = "user"
            self.hog_kernel = False
            if rng.random() < 0.7:
                self.ending = "sleep"
            elif self.ending == "oom":
                self.ending = "halt"

    def describe(self):
        return " ".join("%s=%s" % kv for kv in sorted(vars(self).items()))


class Writer:
    """Assembly for one processor's kernel or one of its blocks."""

    def __init__(self, gen, world, prefix):
        self.g = gen
        self.rng = gen.rng
        self.world = world            # 0 secure, 1 normal
        self.prefix = prefix
        self.lines = []
        self.known = {}               # register -> tag name, when certain
        self.pending = []             # [instructions to go, label]
        self.end_label = None         # a label certain to be further on
        self.later = []               # labels of later blocks
        self.in_loop = False

    # ---- bookkeeping ----
    def emit(self, text):
        self.lines.append("    " + text)

    def tick(self):
        """One step has been written. Labels waiting to be placed go between
        steps, never inside one: a step may first put a value in a register
        and then use it, and a branch must not land between the two."""
        for item in self.pending:
            item[0] -= 1
        while self.pending and self.pending[0][0] <= 0:
            self.label(self.pending.pop(0)[1])

    def label(self, name):
        self.lines.append(name + ":")
        self.known = {}

    def flush(self):
        for _, name in self.pending:
            self.label(name)
        self.pending = []

    def forward(self):
        """A label a few steps further on."""
        name = self.g.fresh(self.prefix)
        self.pending.append([self.rng.randint(1, 6), name])
        self.pending.sort(key=lambda item: item[0])
        return name

    def set(self, reg, tag):
        if reg in (0, COUNTER, ZERO, KSTEP, KTICK):
            return
        if tag is None or (self.world and reg in VOLATILE):
            self.known.pop(reg, None)
        else:
            self.known[reg] = tag

    def dest(self):
        r = self.rng.random()
        if r < 0.04:
            return 0
        pool = [x for x in range(1, 16) if x not in (COUNTER, ZERO)
                and not (self.world == 0 and x in (KSTEP, KTICK))
                and not (self.world == 1 and x == BOX)]
        return self.rng.choice(pool)

    def any(self):
        return self.rng.randint(0, 15)

    def having(self, *tags):
        pool = [r for r, t in self.known.items() if t in tags]
        if "nil" in tags:
            pool.append(0)
        return self.rng.choice(pool) if pool else None

    def reg_with(self, tag):
        """A register holding this tag, as far as can be arranged."""
        if tag == "scons" and self.world:
            return BOX          # what the kernel gave it, if it gave anything
        r = self.having(tag)
        return self.need(tag) if r is None else r

    def need(self, tag):
        """A register with this tag, making one if there is none."""
        r = self.having(tag)
        if r is not None and (r != 0 or tag == "nil"):
            return r
        d = self.dest() or 4
        if tag == "fixnum":
            self.emit("li r%d, %d" % (d, self.small()))
        elif tag == "symbol":
            self.emit("lsym r%d, %d" % (d, self.rng.randint(-131072, 131071)))
        elif tag == "code":
            self.emit("lcode r%d, %s" % (d, self.ahead()))
        elif tag == "cons":
            self.emit("cons r%d, r%d, r%d" % (d, self.any(), self.any()))
        elif tag == "scons":
            self.emit("scons r%d, r%d, r%d" % (d, self.any(), self.any()))
        elif tag == "nil":
            return 0
        if self.world and d in VOLATILE:
            d2 = 4 + self.rng.randint(0, 6)
            self.emit("mov r%d, r%d" % (d2, d))
            d = d2
        self.set(d, tag)
        return d

    def small(self):
        r = self.rng.random()
        if r < 0.5:
            return self.rng.randint(-8, 8)
        if r < 0.8:
            return self.rng.randint(-300, 300)
        return self.rng.choice([131071, -131072, 131070, -131071, 65536, -1, 0, 1])

    def ahead(self):
        """A code address that is certainly further on."""
        pool = [self.end_label] + self.later[:3]
        return self.rng.choice([p for p in pool if p])

    # ---- instructions with operands that fit ----
    def arith(self):
        d = self.dest()
        c = self.rng.random()
        if c < 0.25:
            self.emit("li r%d, %d" % (d, self.small()))
        elif c < 0.5:
            a = self.need("fixnum")
            self.emit("addi r%d, r%d, %d" % (d, a, self.rng.choice(
                [0, 1, -1, 8191, -8192, self.rng.randint(-100, 100)])))
        elif c < 0.9:
            a, b = self.need("fixnum"), self.need("fixnum")
            self.emit("%s r%d, r%d, r%d" % (self.rng.choice(["add", "sub", "mul"]), d, a, b))
        else:
            # Big numbers, to wrap around at 60 bits.
            a = self.need("fixnum")
            self.emit("li r%d, %d" % (a, self.rng.choice([131071, -131072, 99999])))
            for _ in range(self.rng.randint(2, 4)):
                self.emit("mul r%d, r%d, r%d" % (a, a, a))
            self.emit("%s r%d, r%d, r%d" % (self.rng.choice(["add", "sub", "mul"]), d, a, a))
        self.set(d, "fixnum")

    def lists(self):
        c = self.rng.random()
        cells = ("cons",) if self.world else ("cons", "scons")
        if self.world and self.rng.random() < 0.04:
            # Try to open what the kernel gave it.
            op = self.rng.choice(["car", "cdr", "setcar", "setcdr", "xchg"])
            if op in ("setcar", "setcdr"):
                self.emit("%s r%d, r%d" % (op, BOX, self.any()))
            else:
                d = self.dest()
                self.emit("%s r%d, r%d" % (op, d, BOX))
                self.set(d, None)
        elif c < 0.3:
            d = self.dest()
            op = "scons" if (not self.world and self.rng.random() < 0.4) else "cons"
            self.emit("%s r%d, r%d, r%d" % (op, d, self.any(), self.any()))
            self.set(d, op)
        elif c < 0.55:
            d = self.dest()
            a = self.having(*cells, "nil")
            if a is None:
                a = self.need("cons")
            self.emit("%s r%d, r%d" % (self.rng.choice(["car", "cdr"]), d, a))
            self.set(d, None)
        elif c < 0.75:
            p = self.having(*cells)
            if p is None:
                p = self.need("cons")
            self.after_jump()
            self.emit("%s r%d, r%d" % (self.rng.choice(["setcar", "setcdr"]), p, self.any()))
        elif c < 0.9:
            p = self.having(*cells)
            if p is None:
                p = self.need("cons")
            d = self.dest()
            self.after_jump()
            self.emit("xchg r%d, r%d" % (d, p))
            self.set(d, None)
        else:
            self.walk()

    def after_jump(self):
        """Now and then, put the next instruction straight after a jump: the
        processor has thrown away the instruction it fetched behind the
        jump, and this one starts from there."""
        if self.rng.random() < 0.25:
            name = self.g.fresh(self.prefix)
            self.emit("jmp %s" % name)
            self.lines.append(name + ":")    # reached only from that jump

    def walk(self):
        """Build a list and go down it, with a tag check at every step."""
        if self.in_loop:
            return self.lists()
        self.flush()
        p, x = 4 + self.rng.randint(0, 3), 8 + self.rng.randint(0, 1)
        n = self.rng.randint(1, 6)
        top = self.g.fresh(self.prefix)
        out = self.g.fresh(self.prefix)
        self.emit("li r%d, %d" % (COUNTER, n))
        self.label(top)
        self.emit("cons r%d, r%d, r%d" % (p, COUNTER, p if self.rng.random() < 0.9 else 0))
        self.emit("addi r%d, r%d, -1" % (COUNTER, COUNTER))
        self.emit("li r11, 0")
        self.emit("bne r%d, r11, %s" % (COUNTER, top))
        self.emit("li r%d, %d" % (COUNTER, n + self.rng.randint(0, 2)))
        top2 = self.g.fresh(self.prefix)
        self.label(top2)
        self.emit("bntag r%d, cons, %s" % (p, out))
        self.emit("car r%d, r%d" % (x, p))
        self.emit("cdr r%d, r%d" % (p, p))
        self.emit("addi r%d, r%d, -1" % (COUNTER, COUNTER))
        self.emit("li r11, 0")
        self.emit("bne r%d, r11, %s" % (COUNTER, top2))
        self.label(out)

    def branch(self):
        c = self.rng.random()
        if c < 0.25:
            self.emit("%s r%d, r%d, %s" % (self.rng.choice(["beq", "bne"]),
                                           self.any(), self.any(), self.forward()))
        elif c < 0.4:
            a = self.having("cons", "scons")
            if a is not None:      # the same cell under two names, or two cells
                d = self.dest()
                self.emit("mov r%d, r%d" % (d, a))
                self.set(d, self.known.get(a))
                self.emit("%s r%d, r%d, %s" % (self.rng.choice(["beq", "bne"]),
                                               d, a, self.forward()))
            else:
                self.need("cons")
        elif c < 0.6:
            a, b = self.need("fixnum"), self.need("fixnum")
            self.emit("blt r%d, r%d, %s" % (a, b, self.forward()))
        elif c < 0.66:
            a, b = self.having("cons", "scons"), self.having("cons", "scons")
            if a is not None and a != b:      # most likely two different cells
                self.emit("%s r%d, r%d, %s" % (self.rng.choice(["beq", "bne"]),
                                               a, b, self.forward()))
            else:
                self.need("cons")
        elif c < 0.85:
            # A register of each tag against each tag, and against the tag
            # numbers no word has.
            r = self.reg_with(self.rng.choice(TAGS))
            tag = self.rng.choice(TAGS) if self.rng.random() < 0.85 else \
                str(self.rng.randint(6, 15))
            op = self.rng.choice(["btag", "bntag"])
            self.emit("%s r%d, %s, %s" % (op, r, tag, self.forward()))
            if op == "bntag" and tag in TAGS:  # falling through, the tag is known
                self.set(r, tag)
        elif c < 0.9:
            self.emit("jmp %s" % self.forward())
        elif c < 0.95:
            d = self.dest()
            self.emit("jal r%d, %s" % (d, self.forward()))
            self.set(d, None)          # a return address: jumping to it goes back
        else:
            a = self.need("code")
            self.emit("jr r%d" % a)

    def loop(self, body):
        if self.in_loop:
            return self.arith()
        self.flush()
        top = self.g.fresh(self.prefix)
        self.emit("li r%d, %d" % (COUNTER, self.rng.choice([1, 2, 3, 5, 9])))
        self.label(top)
        self.in_loop = True
        for _ in range(self.rng.randint(2, 7)):
            body()
            self.tick()
        self.flush()
        self.in_loop = False
        self.emit("addi r%d, r%d, -1" % (COUNTER, COUNTER))
        self.emit("li r11, 0")
        self.emit("bne r%d, r11, %s" % (COUNTER, top))
        self.known = {}

    def kernel(self):
        """Secure-world instructions. In the normal world: an SVC."""
        if self.world:
            self.emit("svc")
            return
        g, c = self.g, self.rng.random()
        if c < 0.22:
            d = self.dest()
            name = self.rng.choice(READABLE)
            if name == "kstate" and not self.g.owner(self.prefix):
                name = "cause"
            self.emit("mfs r%d, %s" % (d, name))
            self.set(d, None if name == "kstate" else ("code" if name == "epc" else "fixnum"))
        elif c < 0.36:
            # Only the registers a program is told not to rely on.
            self.emit("setu r%d, r%d" % (self.rng.choice((0,) + VOLATILE), self.any()))
        elif c < 0.5:
            d = self.dest()
            self.emit("getu r%d, r%d" % (d, BOX if self.rng.random() < 0.2 else self.any()))
            self.set(d, None)
        elif c < 0.6:
            self.emit("out r%d" % self.any())
        elif c < 0.7 and g.owner(self.prefix):
            self.emit("mts kstate, r%d" % self.any())
        elif c < 0.78:
            self.emit("mts kick, r%d" % self.any())
        elif c < 0.84:
            a = self.need("code")
            self.emit("mts epc, r%d" % a)
        elif c < 0.88 and g.ncpu == 1:
            a = self.need("code")
            self.emit("mts boot, r%d" % a)
        elif c < 0.93:
            if self.rng.random() < 0.3 and g.owner(self.prefix):
                self.emit("li r1, %d" % self.rng.choice([0, 2, 6, g.knobs.cells]))
                self.set(1, "fixnum")
                self.emit("mts reserve, r1")
            else:
                self.emit("li r1, %d" % self.rng.choice([0, 1, 2, 3, 7, 40]))
                self.set(1, "fixnum")
                self.emit("mts timer, r1")
        elif c < 0.96:
            self.emit("gc")
            if self.rng.random() < 0.8:
                d = self.dest()
                self.emit("mfs r%d, ulive" % d)
                self.set(d, "fixnum")
        else:
            self.lists()

    def misc(self):
        c = self.rng.random()
        d = self.dest()
        if c < 0.3:
            self.emit("mov r%d, r%d" % (d, self.any()))
            self.set(d, None)
        elif c < 0.5:
            self.emit("lsym r%d, %d" % (d, self.rng.choice([0, 1, -1, self.rng.randint(-131072, 131071)])))
            self.set(d, "symbol")
        elif c < 0.7:
            self.emit("lcode r%d, %s" % (d, self.ahead()))
            self.set(d, "code")
        elif c < 0.78:
            self.emit("gc")
            if self.rng.random() < 0.6:      # and straight on into the heap
                self.lists()
        elif c < 0.9:
            self.loop(self.step_safe)
        else:
            self.kernel()

    def step_safe(self):
        a, l, b, k, m = PROFILES[self.g.knobs.profile]
        r = self.rng.random() * (a + l + b + k + m)
        if r < a:
            self.arith()
        elif r < a + l:
            self.lists()
        elif r < a + l + b:
            self.branch()
        elif r < a + l + b + k:
            self.kernel()
        else:
            self.misc()

    # ---- instructions chosen blind, or wrong on purpose ----
    def mistake(self, certain=False):
        """An instruction given operands of tags chosen at random, most of
        them wrong for it. With `certain`, wrong for sure."""
        rng = self.rng
        ops = ["car", "cdr", "setcar", "setcdr", "xchg"]
        if certain:
            ops = ops * 3 + ["add", "sub", "mul", "blt", "addi"]
        else:
            # Arithmetic has the most combinations of two tags to get through.
            ops += ["add", "sub", "mul"] * 3 + ["blt"] * 3 + ["addi", "jr"]
        op = rng.choice(ops)
        d = self.dest()
        if op in ("add", "sub", "mul", "blt"):
            ta, tb = rng.choice(TAGS), rng.choice(TAGS)
            if certain and ta == tb == "fixnum":
                tb = rng.choice(TAGS[1:])
            a, b = self.reg_with(ta), self.reg_with(tb)
            if op == "blt":
                self.emit("blt r%d, r%d, %s" % (a, b, self.ahead()))
            else:
                self.emit("%s r%d, r%d, r%d" % (op, d, a, b))
        elif op == "addi":
            a = self.reg_with(rng.choice(TAGS[1:] if certain else TAGS))
            self.emit("addi r%d, r%d, %d" % (d, a, rng.randint(-3, 3)))
        elif op == "jr":
            self.emit("jr r%d" % self.reg_with(rng.choice(TAGS)))
        else:
            wrong = NOT_A_CELL + ([] if op in ("car", "cdr") else ["nil"])
            p = self.reg_with(rng.choice(wrong if certain else TAGS))
            if op in ("car", "cdr", "xchg"):
                self.emit("%s r%d, r%d" % (op, d, p))
            else:
                self.emit("%s r%d, r%d" % (op, p, self.any()))
        self.set(d, None)

    def step_risky(self):
        rng = self.rng
        c = rng.random()
        r = lambda: "r%d" % rng.randint(0, 15)
        if c < 0.3:
            self.mistake()
        elif c < 0.45:
            # Any instruction, any registers: whatever the tags turn out to be.
            op = rng.choice(["add", "sub", "mul", "addi", "car", "cdr", "setcar",
                             "setcdr", "xchg", "jr", "blt", "cons", "mov"])
            if op in ("add", "sub", "mul", "cons"):
                self.emit("%s %s, %s, %s" % (op, r(), r(), r()))
            elif op == "addi":
                self.emit("addi %s, %s, %d" % (r(), r(), rng.randint(-5, 5)))
            elif op == "jr":
                self.emit("jr %s" % r())
            elif op == "blt":
                self.emit("blt %s, %s, %s" % (r(), r(), self.forward()))
            else:
                self.emit("%s %s, %s" % (op, r(), r()))
            self.known = {}
        elif c < 0.57:
            # A word that is not an instruction, or one with odd fields.
            choice = rng.random()
            if choice < 0.3:
                word = rng.getrandbits(26)                       # opcode 0
            elif choice < 0.6:
                word = (rng.randint(0x21, 0x3F) << 26) | rng.getrandbits(26)
            elif choice < 0.8:   # MFS or MTS with any special register number
                word = (rng.choice([0x1B, 0x1C]) << 26) | rng.getrandbits(26)
            else:                # a branch on a tag number no word has
                self.emit("%s r%d, %d, %s" % (rng.choice(["btag", "bntag"]), rng.randint(0, 15),
                                              rng.randint(6, 15), self.forward()))
                return
            self.emit(".word %d" % word)
            self.known = {}
        elif c < 0.72:
            # The other world's instructions.
            if self.world:
                op = rng.choice(["halt", "scons r4, r5, r6", "eret", "mfs r4, cause",
                                 "mts timer, r4", "getu r4, r5", "setu r4, r5", "out r4",
                                 "mfs r5, kstate", "mts kstate, r5"])
                self.emit(op)
            else:
                self.emit(rng.choice(["mts epc, %s" % r(), "mts timer, %s" % r(),
                                      "mts boot, %s" % r(), "mts reserve, r0"]))
        elif c < 0.82 and self.world:
            # Kernel code, run or pointed to from the normal world.
            target = rng.choice(self.g.kernel_labels)
            self.emit(rng.choice(["jmp %s", "jal r5, %s", "lcode r5, %s"]) % target)
            self.known = {}
        elif self.world:
            # A sealed box: the secure pointer the kernel left in a register.
            op = rng.choice(["car", "cdr", "setcar", "setcdr", "xchg", "mov", "cons"])
            if op in ("setcar", "setcdr"):
                self.emit("%s r%d, r%d" % (op, BOX, self.any()))
            elif op == "cons":       # a secure pointer inside an ordinary cell
                d = self.dest()
                self.emit("cons r%d, r%d, r%d" % (d, BOX, self.any()))
                self.set(d, "cons")
            else:
                d = self.dest()
                self.emit("%s r%d, r%d" % (op, d, BOX))
                self.set(d, None)
        else:
            self.emit("svc" if rng.random() < 0.3 else "jr %s" % r())

    def body(self, n, risk):
        for _ in range(n):
            if self.rng.random() < risk:
                self.step_risky()
            else:
                self.step_safe()
            self.tick()


class Program:
    def __init__(self, seed, aw=8, ncpu=1, style=None):
        self.rng = random.Random(seed)
        self.seed, self.aw, self.ncpu, self.style = seed, aw, ncpu, style
        self.knobs = Knobs(self.rng, aw, ncpu, style)
        self.counter = 0
        self.kernel_labels = ["boot", "vector"]
        # With several processors, one of them has KSTATE and RESERVE to
        # itself: a pointer left in KSTATE by one and read by another would
        # be a shared cell.
        self.owner_cpu = self.rng.randrange(ncpu)
        self.text = self.build()

    def fresh(self, prefix):
        self.counter += 1
        return "%sL%d" % (prefix, self.counter)

    def owner(self, prefix):
        return self.ncpu == 1 or prefix == "c%d_" % self.owner_cpu

    # ---- one processor's kernel and blocks ----
    def processor(self, cpu, knobs):
        rng = self.rng
        p = "c%d_" % cpu
        nblocks = knobs.blocks
        blocks = ["%sb%d" % (p, i) for i in range(nblocks)]
        k = []        # kernel lines
        u = []        # user lines

        def writer(world, end, later):
            w = Writer(self, world, p)
            w.end_label = end
            w.later = later
            return w

        # boot
        k.append("%sboot:" % p)
        w = writer(0, "%sboot_end" % p, [])
        w.emit("li r%d, 0" % KSTEP)
        w.emit("li r%d, 0" % KTICK)
        if knobs.seclimit != "never":
            w.emit("li r1, %s" % ("user" if knobs.seclimit == "user" else "%sfault" % p))
            w.emit("mts seclimit, r1")
        if knobs.reserve and self.owner(p):
            w.emit("li r1, %d" % (2 * min(knobs.reserve, knobs.cells)))
            w.emit("mts reserve, r1")
        w.body(knobs.kernel_work * 2 + knobs.secure_len, knobs.risk_kernel)
        if knobs.hog_kernel:
            w.flush()
            w.emit("li r%d, %d" % (COUNTER, rng.randint(knobs.cells // 2, knobs.cells - 2)))
            top = self.fresh(p)
            w.label(top)
            w.emit("%s r9, r%d, r9" % (rng.choice(["cons", "scons"]), COUNTER))
            w.emit("addi r%d, r%d, -1" % (COUNTER, COUNTER))
            w.emit("li r11, 0")
            w.emit("bne r%d, r11, %s" % (COUNTER, top))
        w.flush()
        w.label("%sboot_end" % p)
        if knobs.box:
            w.emit("scons r4, r%d, r%d" % (w.any(), w.any()))
            w.emit("setu r%d, r4" % BOX)
        w.emit("lcode r1, %s" % blocks[0])
        w.emit("mts epc, r1")
        self.arm_timer(w, knobs)
        self.leave(w)
        k += w.lines

        # vector
        k.append("%svector:" % p)
        w = writer(0, "%sdispatch" % p, [])
        w.body(knobs.kernel_work, knobs.risk_kernel)
        w.flush()
        w.label("%sdispatch" % p)
        w.emit("mfs r1, cause")
        w.emit("li r2, 8")
        w.emit("blt r1, r2, %sfault" % p)
        # Every so many entries without a fault, move on anyway, so that a
        # program going round in circles under a timer still ends.
        w.emit("addi r%d, r%d, 1" % (KTICK, KTICK))
        w.emit("li r2, %d" % rng.choice([40, 150, 400]))
        w.emit("blt r2, r%d, %sfault" % (KTICK, p))
        if rng.random() < 0.5:
            self.arm_timer(w, knobs)
        self.leave(w)
        w.label("%sfault" % p)
        if knobs.clear_on_fault:
            for reg in rng.sample(range(1, 16), rng.randint(1, 8)):
                if reg not in (COUNTER, BOX):
                    w.emit("setu r%d, r0" % reg)
        w.emit("li r%d, 0" % KTICK)
        w.emit("addi r%d, r%d, 1" % (KSTEP, KSTEP))
        for i in range(1, nblocks):
            w.emit("li r2, %d" % i)
            w.emit("beq r%d, r2, %sgo%d" % (KSTEP, p, i))
        w.emit("jmp %sdone" % p)
        for i in range(1, nblocks):
            w.label("%sgo%d" % (p, i))
            w.emit("lcode r1, %s" % blocks[i])
            w.emit("mts epc, r1")
            if rng.random() < 0.3:
                self.arm_timer(w, knobs)
            self.leave(w)
        w.label("%sdone" % p)
        self.ending(w, knobs, p, blocks)
        k += w.lines

        # the normal world's blocks
        for i, name in enumerate(blocks):
            w = writer(1, name + "_end", blocks[i + 1:])
            w.label(name)
            if knobs.hog_user and i == nblocks // 2:
                top = self.fresh(p)
                w.emit("li r%d, %d" % (COUNTER, rng.randint(knobs.cells // 3, 2 * knobs.cells)))
                w.label(top)
                w.emit("cons r9, r%d, r9" % COUNTER)
                w.emit("addi r%d, r%d, -1" % (COUNTER, COUNTER))
                w.emit("li r11, 0")
                w.emit("bne r%d, r11, %s" % (COUNTER, top))
            w.body(rng.randint(knobs.block_len // 2, knobs.block_len), knobs.risk_user)
            w.flush()
            w.label(name + "_end")
            if rng.random() < 0.6:
                w.mistake()
            if rng.random() < 0.5:
                w.emit("svc")
            u += w.lines
        u.append("    halt                       ; not allowed here: a fault, and the last one")
        u.append("    jmp %s" % blocks[-1])
        return k, u

    def leave(self, w):
        """ERET, with something different in front of it now and then."""
        c = self.rng.random()
        if c < 0.08:
            w.emit("li r4, %d" % w.small())
        elif c < 0.16:
            w.emit("car r4, r0")
        elif c < 0.24:
            w.emit("cons r4, r0, r0")
        elif c < 0.32:
            w.emit("cons r4, r0, r0")
            w.emit("setcar r4, r4")
        elif c < 0.40:
            w.emit("cons r4, r0, r0")
            w.emit("xchg r5, r4")
        elif c < 0.48:
            name = self.fresh(w.prefix)
            w.emit("jmp %s" % name)
            w.label(name)
        elif c < 0.52:
            w.emit("gc")
        w.emit("eret")

    def arm_timer(self, w, knobs):
        rng = self.rng
        if knobs.timer == "off":
            return
        value = {"one": 1, "short": rng.randint(1, 9), "long": rng.randint(20, 200)}[knobs.timer]
        w.emit("li r1, %d" % value)
        w.set(1, "fixnum")
        w.emit("mts timer, r1")

    def ending(self, w, knobs, p, blocks):
        rng = self.rng
        e = knobs.ending
        if e == "halt-gc":
            w.emit("gc")
            w.emit("mfs r1, ulive")
        elif e == "type":
            w.mistake(certain=True)
        elif e == "jump":
            w.emit("jr r%d" % w.reg_with(rng.choice([t for t in TAGS if t != "code"])))
        elif e == "illegal-zero":
            w.emit(".word %d" % rng.getrandbits(26))
        elif e == "illegal-high":
            w.emit(".word %d" % ((rng.randint(0x21, 0x3F) << 26) | rng.getrandbits(26)))
        elif e == "svc":
            w.emit("svc")
        elif e == "mfs-bad":
            w.emit(".word %d" % ((0x1B << 26) | (1 << 22) | (rng.randint(9, 15) << 18)))
        elif e == "mts-bad":
            w.emit(".word %d" % ((0x1C << 26) | (rng.choice([1, 6, 7, 8, 12, 13, 14, 15]) << 22)))
        elif e == "mts-type":
            name = rng.choice(["epc", "boot", "timer", "seclimit", "reserve"])
            right = "code" if name in ("epc", "boot") else "fixnum"
            w.emit("mts %s, r%d" % (name, w.reg_with(rng.choice([t for t in TAGS if t != right]))))
        elif e == "prot":
            w.emit("jmp %s" % rng.choice(blocks))
        elif e == "oom":
            top = self.fresh(p)
            w.label(top)
            w.emit("%s r9, r9, r9" % rng.choice(["cons", "scons"]))
            w.emit("jmp %s" % top)
        elif e == "sleep":
            top = self.fresh(p)
            reg = w.reg_with(rng.choice(TAGS))
            w.label(top)
            w.emit("mts wait, r%d" % reg)
            w.emit("jmp %s" % top)
        w.emit("halt")

    def build(self):
        rng = self.rng
        lines = ["; seed %d  aw %d  ncpu %d" % (self.seed, self.aw, self.ncpu),
                 "; %s" % self.knobs.describe()]
        if self.ncpu == 1:
            self.kernel_labels = ["boot", "vector", "c0_boot", "c0_vector", "c0_dispatch",
                                  "c0_fault", "c0_done"]
            k, u = self.processor(0, self.knobs)
            lines += ["    jmp c0_boot", "    jmp c0_vector", "boot:", "vector:"] + k
            lines += ["user:"] + u
            return "\n".join(lines) + "\n"

        self.kernel_labels = ["boot", "vector"] + ["c%d_fault" % n for n in range(self.ncpu)]
        ks, us = [], []
        for cpu in range(self.ncpu):
            knobs = self.knobs if cpu == 0 else Knobs(rng, self.aw, self.ncpu, self.style)
            knobs.reserve = min(knobs.reserve, 8)
            knobs.hog_user = False
            lines.append("; cpu %d: %s" % (cpu, knobs.describe()))
            k, u = self.processor(cpu, knobs)
            ks += k
            us += u
        lines += ["    jmp boot", "    jmp vector"]
        # Every processor comes in at the same two addresses and finds its
        # own code by its number. Processor 0 starts the others first.
        lines += ["boot:", "    lcode r1, start", "    mts boot, r1", "start:", "    mfs r1, cpu"]
        for cpu in range(1, self.ncpu):
            lines += ["    li r2, %d" % cpu, "    beq r1, r2, c%d_boot" % cpu]
        lines += ["    jmp c0_boot", "vector:", "    mfs r1, cpu"]
        for cpu in range(1, self.ncpu):
            lines += ["    li r2, %d" % cpu, "    beq r1, r2, c%d_vector" % cpu]
        lines += ["    jmp c0_vector"] + ks + ["user:"] + us
        return "\n".join(lines) + "\n"


def walks(seed, aw, ncpu):
    """A program of the style "walk": build a list, then walk it again and
    again with garbage made in between.

    The random programs touch cells in no order, so the stride predictor
    mostly follows the allocation pointer. This is the pattern it was built
    for: one instruction reaching the next cell of a list each time round a
    loop, so that the line it wants has been fetched before it asks. What
    the loop does to each cell, and whether the cells are secure, is drawn
    at random, and so is how full the heap is: a list that takes most of it
    leaves the collector running while the kernel still allocates.

    A list is linked through its cdrs or, in some programs, through its
    cars. Then the loop knows the next cell before it has touched it, and
    the first thing to reach that cell's line can be a write to its cdr.

    Some programs end by making a cell, writing to it, dropping it and
    collecting twice. The next cell is then made at the address of the last
    write, which the predictor has to take as no step at all.

    Everything runs in the secure world. With several processors each
    builds and walks a list of its own, of a different length.
    """
    rng = random.Random(seed * 7919 + 13)
    cells = 1 << (aw - 2)                     # cells in one half of the heap
    # all the lists together fill this much of the heap
    longest = max(4, int(cells * rng.choice([0.2, 0.4, 0.6, 0.8])) // ncpu - ncpu)
    length = rng.randint(max(3, longest // 2), longest)
    rounds = rng.randint(2, 8)
    garbage = rng.choice([0, 2, cells // 4, cells // 2, cells])
    make, waste = rng.choice(["cons", "scons"]), rng.choice(["cons", "scons"])
    touch = rng.choice(["", "car r3, r2", "xchg r4, r2", "setcar r2, r4", "setcar r2, r13",
                        "car r3, r2\n    setcar r2, r3", "xchg r4, r2\n    xchg r4, r2"])
    collect = rng.choice(["", "", "gc"])
    # Garbage is made one cell each time round a loop, or several with
    # nothing in between. Back to back, the kernel can ask for a cell in the
    # very cycles in which a background collection is finishing.
    burst = rng.choice([1, 1, 2, 4])
    by_car = rng.random() < 0.3
    ahead = rng.choice(["setcdr r3, r4", "setcdr r3, r4", "cdr r5, r3", ""])
    again = rng.random() < 0.5
    lines = ["; seed %d  aw %d  ncpu %d  style walk" % (seed, aw, ncpu),
             "; list of %d %s cells linked by %s, %d rounds, %d x %d %s cells of garbage "
             "each, %s" % (length, make, "car" if by_car else "cdr", rounds, garbage, burst,
                           waste, collect or "no gc"),
             "    jmp boot", "    jmp boot", "boot:"]
    if ncpu > 1:
        lines += ["    lcode r1, start", "    mts boot, r1", "start:"]
    lines += ["    mov r1, r0",               # the list starts empty
              "    mfs r6, cpu",
              "    li r12, %d" % length,
              "    add r12, r12, r6",          # a different length on each processor
              "    li r4, 7",
              "    li r11, 0",
              "build:",
              "    %s r1, %s" % (make, "r1, r12" if by_car else "r12, r1"),
              "    addi r12, r12, -1",
              "    bne r12, r11, build",
              "    li r13, %d" % rounds,
              "round:"]
    if collect:
        lines += ["    " + collect]
    lines += ["    mov r2, r1", "walk:"]
    if by_car:
        lines += ["    car r3, r2",
                  "    btag r3, nil, walked"]
        if ahead:
            lines += ["    " + ahead]
        lines += ["    mov r2, r3",
                  "    jmp walk",
                  "walked:"]
    else:
        if touch:
            lines += ["    " + touch]
        lines += ["    cdr r2, r2",
                  "    bntag r2, nil, walk"]
    if garbage:
        lines += ["    li r12, %d" % garbage,
                  "waste:"]
        lines += ["    %s r5, r12, r0" % waste] * burst
        lines += ["    addi r12, r12, -1",
                  "    bne r12, r11, waste"]
    lines += ["    addi r13, r13, -1",
              "    bne r13, r11, round"]
    if again:
        lines += ["    mov r3, r0",
                  "    mov r5, r0",
                  "    gc",                       # only the list is left, packed
                  "    %s r5, r4, r0" % waste,
                  "    setcar r5, r4",            # the last word written ...
                  "    mov r5, r0",
                  "    gc",
                  "    gc",
                  "    %s r5, r4, r0" % waste]    # ... is where the next cell goes
    lines += ["    halt"]
    return "\n".join(lines) + "\n"


def generate(seed, aw=8, ncpu=1, style=None):
    """Assembly text for one random program."""
    if style == "walk":
        return walks(seed, aw, ncpu)
    return Program(seed, aw, ncpu, style).text


if __name__ == "__main__":
    import sys
    print(generate(int(sys.argv[1]) if len(sys.argv) > 1 else 1,
                   int(sys.argv[2]) if len(sys.argv) > 2 else 8,
                   int(sys.argv[3]) if len(sys.argv) > 3 else 1), end="")
