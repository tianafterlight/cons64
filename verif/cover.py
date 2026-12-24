"""Functional coverage for the cons64 testbench.

A coverage plan is a list of groups, each a list of named bins: things that
have to be seen happening before the random testing counts as finished. The
plan below is written out in full before any test runs, so a bin that is
never hit shows up as a hole instead of going unnoticed.

Each simulation writes the bins it hit to a JSON file. run.py adds the files
up and reports the holes; any hole fails the run.

Something seen that the plan does not list is kept too, under "unplanned":
it means the plan is missing a case, which is worth knowing about.
"""
import json

TAGS = ["fixnum", "cons", "nil", "symbol", "code", "scons"]
WORLDS = ["S", "N"]                       # secure, normal
CAUSES = {1: "type", 2: "oom", 3: "illegal", 4: "jump", 5: "prot", 6: "priv",
          8: "svc", 9: "timer"}

CORE_STATES = ["FETCH", "EXEC", "LOAD", "CONS2", "GCWAIT", "GCCHK", "HALT",
               "TRAP", "BAR", "GCIDLE", "PARK", "XW"]
GC_STATES = ["IDLE", "ROOT", "FWD", "FWD2", "COPY1", "COPY2", "COPY3",
             "WRDEST", "NEXT", "SCAN", "SCAN2", "DONE"]
CACHE_STATES = ["IDLE", "LAT", "EVICT", "FILL", "ALLOC"]

READ_SPECIALS = ["epc", "cause", "kstate", "timer", "seclimit", "reserve",
                 "ulive", "cpu", "ncpu"]
WRITE_SPECIALS = ["epc", "kstate", "timer", "seclimit", "reserve", "boot",
                  "kick", "wait"]
TYPED_SPECIALS = ["epc", "timer", "seclimit", "reserve", "boot"]
PRIVILEGED = ["halt", "scons", "eret", "mfs", "mts", "getu", "setu", "out"]
EQ_KINDS = ["tags-differ", "same-cell", "two-cells", "equal", "unequal"]
CELL_OPS = ["car", "cdr", "setcar", "setcdr", "xchg"]

# Instruction classes, for "what came just before what".
CLASSES = ["arith", "load", "store", "xchg", "cons", "taken", "not-taken",
           "gc", "kernel", "eret", "entry"]
CLASS_OF = {}
for _op in ("li", "lsym", "mov", "add", "sub", "mul", "addi", "lcode"):
    CLASS_OF[_op] = "arith"
for _op in ("car", "cdr"):
    CLASS_OF[_op] = "load"
for _op in ("setcar", "setcdr"):
    CLASS_OF[_op] = "store"
for _op in ("mfs", "mts", "getu", "setu", "out"):
    CLASS_OF[_op] = "kernel"
CLASS_OF.update({"xchg": "xchg", "cons": "cons", "scons": "cons", "gc": "gc",
                 "eret": "eret"})
WRITES_RD = ["li", "lsym", "mov", "add", "sub", "mul", "addi", "cons", "scons",
             "car", "cdr", "xchg", "jal", "lcode", "mfs", "getu", "setu"]


def event_class(ev):
    """The class of a model event, or None for one that ends the run."""
    if ev.kind == "kenter":
        return "entry"
    if ev.kind != "retire":
        return None
    if ev.taken is not None:
        return "taken" if ev.taken else "not-taken"
    return CLASS_OF.get(ev.op)


def plan():
    """The whole plan: {group: [bin, ...]}."""
    g = {}

    # 1. Every instruction, in each world it can run in, down every path the
    #    specification gives it.
    both = (["li", "lsym", "mov", "add", "sub", "mul", "addi",
             "add:type", "sub:type", "mul:type", "addi:type",
             "cons", "cons:oom",
             "car:nil", "car:cons", "car:type", "cdr:nil", "cdr:cons", "cdr:type",
             "setcar:cons", "setcar:type", "setcdr:cons", "setcdr:type",
             "xchg:cons", "xchg:type",
             "jmp", "jal", "lcode", "jr", "jr:jump", "blt", "blt:type",
             "btag", "bntag", "gc", "illegal:zero", "illegal:high",
             "wrong-world-code"]
            + ["%s:%s" % (op, k) for op in ("beq", "bne") for k in EQ_KINDS])
    secure = (["halt", "scons", "scons:oom", "svc:secure", "eret", "getu", "setu", "out",
               "mfs:illegal", "mts:illegal"]
              + ["%s:scons" % op for op in CELL_OPS]
              + ["mfs:" + n for n in READ_SPECIALS]
              + ["mts:" + n for n in WRITE_SPECIALS]
              + ["mts:%s:type" % n for n in TYPED_SPECIALS])
    normal = (["svc", "interrupt"]
              + [op + ":priv" for op in PRIVILEGED]
              # a secure cell refused by the processor (the pointer's tag) ...
              + [op + ":prot" for op in CELL_OPS]
              # ... and, with that check switched off, by the memory
              + [op + ":prot-memory" for op in CELL_OPS])
    g["instruction"] = (["S " + c for c in both + secure] + ["N " + c for c in both + normal])

    g["branch"] = ["%s %s %s" % (w, op, t) for w in WORLDS
                   for op in ("beq", "bne", "blt", "btag", "bntag")
                   for t in ("taken", "not-taken")]

    # 2. Every cause, in each world: a fault stops the secure world and
    #    enters the kernel from the normal world.
    g["cause"] = (["S " + c for c in ("type", "oom", "illegal", "jump", "prot")]
                  + ["N " + c for c in CAUSES.values()])

    # 3. Operands of every tag.
    g["arithmetic operands"] = ["%s %s %s" % (op, a, b) for op in ("add", "sub", "mul")
                                for a in TAGS for b in TAGS]
    g["addi operand"] = list(TAGS)
    g["blt operands"] = ["%s %s" % (a, b) for a in TAGS for b in TAGS]
    g["jr operand"] = ["%s %s" % (w, t) for w in WORLDS for t in TAGS]
    g["cell operand"] = ["%s %s %s" % (w, op, t) for w in WORLDS for op in CELL_OPS for t in TAGS]
    g["word read from a cell"] = ["%s %s" % (op, t) for op in ("car", "cdr", "xchg") for t in TAGS]
    g["word written to a cell"] = ["%s %s" % (op, t) for op in
                                   ("setcar", "setcdr", "xchg", "cons car", "cons cdr",
                                    "scons car", "scons cdr") for t in TAGS]
    g["tag test"] = ["%s %s is-%s" % (op, t, lit) for op in ("btag", "bntag")
                     for t in TAGS for lit in TAGS + ["other"]]
    g["special register written"] = ["%s %s" % (n, t) for n in WRITE_SPECIALS for t in TAGS]
    g["word moved"] = ["%s %s" % (op, t) for op in ("S mov", "N mov", "getu", "setu", "out")
                       for t in TAGS]
    g["r0 as destination"] = list(WRITES_RD)

    # 4. Numbers.
    g["numbers"] = (["%s %s" % (op, k) for op in ("add", "sub", "mul")
                     for k in ("wraps", "fits", "negative result")]
                    + ["blt neg<neg taken", "blt neg<neg not-taken", "blt pos<pos taken",
                       "blt pos<pos not-taken", "blt neg<pos taken", "blt pos<neg not-taken",
                       "blt equal",
                       "li negative", "li zero", "li positive", "li largest", "li smallest",
                       "addi negative", "addi zero", "addi positive", "addi largest",
                       "addi smallest", "lsym largest"])

    # 5. The timer and the ways into the kernel.
    g["timer"] = ["interrupt before the first instruction",
                  "interrupt after 1 instruction", "interrupt after 2 to 9",
                  "interrupt after 10 or more",
                  "svc with the timer running", "fault with the timer running",
                  "timer set while an interrupt is pending",
                  "timer switched off", "eret with the timer off"]
    g["consecutive"] = ["%s then %s" % (a, b) for a in CLASSES for b in CLASSES
                        if consecutive_possible(a, b)]

    # 6. The collector, seen from the hardware.
    g["core state"] = list(CORE_STATES)
    g["collector state"] = (["full " + s for s in GC_STATES if s != "IDLE"]
                            + ["background " + s for s in GC_STATES if s not in ("IDLE",)])
    g["collection"] = ["%s %s" % (w, why) for w in WORLDS
                       for why in ("no room", "gc instruction", "background")]
    g["collector work"] = ["word back to a register", "word back to the heap",
                           "word to a waiting processor",
                           "scans the next word", "chases a cdr", "serves a load",
                           "crowded at the start", "not crowded at the start",
                           "program waits for it to catch up",
                           "program waits for a background collection to end"]
    g["read barrier"] = ["car", "cdr", "xchg"]
    g["while collecting"] = ([c for c in CLASSES]
                             + ["entry by timer", "entry by svc", "entry by fault"])

    # 7. The memory system (built with caches).
    g["cache state"] = ["%s %s" % (lvl, s) for lvl in ("L1", "L2", "L3") for s in CACHE_STATES
                        if not (lvl == "L1" and s == "LAT")]     # L1 answers at once
    g["cache"] = ["L1 hit", "L1 miss", "L2 hit", "L2 miss", "L3 hit", "L3 miss",
                  "prefetch issued", "prefetch used",
                  "wait 1 cycle", "wait 2 to 7", "wait 8 to 39", "wait 40 or more",
                  "collector made to wait by the program"]

    # 8. Several processors.
    cpus = range(4)
    g["processor"] = (["cpu%d %s" % (n, w) for n in cpus for w in WORLDS]
                      + ["cpu%d served" % n for n in cpus])
    g["sharing"] = ["waits for another's cell to be finished",
                    "waits for another's exchange",
                    "collector goes first",
                    "others told to stop for a collection",
                    "two ask for a collection together",
                    "asked by a processor other than 0",
                    "interrupted in the secure world", "interrupted in the normal world",
                    "interrupted while asleep", "interrupted twice before taking it",
                    "woken", "started by boot",
                    "two write shared registers together",
                    "stopped by another's halt or fault"]
    return g


def consecutive_possible(a, b):
    """Can an event of class b directly follow one of class a, on one
    processor? The kernel is entered at one address, which holds a jump; ERET
    lands in the normal world, where the kernel's instructions are faults,
    and only the normal world enters the kernel."""
    if a == "entry":
        return b == "taken"
    if a == "kernel" and b == "entry":
        return False            # the normal world completes no kernel instruction
    if a == "eret":
        return b not in ("eret", "kernel")
    if b == "eret":
        return a != "entry"
    return True


class Coverage:
    def __init__(self):
        self.goal = {grp: dict.fromkeys(bins, 0) for grp, bins in plan().items()}
        self.unplanned = {}

    def hit(self, group, name, n=1):
        bins = self.goal[group]
        if name in bins:
            bins[name] += n
        else:
            extra = self.unplanned.setdefault(group, {})
            extra[name] = extra.get(name, 0) + n

    def save(self, path, **meta):
        with open(path, "w") as f:
            json.dump({"meta": meta, "goal": self.goal, "unplanned": self.unplanned}, f)

    def add(self, data):
        for grp, bins in data["goal"].items():
            for name, n in bins.items():
                if n:
                    self.hit(grp, name, n)
        for grp, bins in data.get("unplanned", {}).items():
            for name, n in bins.items():
                extra = self.unplanned.setdefault(grp, {})
                extra[name] = extra.get(name, 0) + n

    def load(self, path):
        with open(path) as f:
            self.add(json.load(f))

    def totals(self):
        total = sum(len(b) for b in self.goal.values())
        hit = sum(1 for b in self.goal.values() for n in b.values() if n)
        return hit, total

    def holes(self):
        return [(grp, name) for grp, bins in self.goal.items()
                for name, n in bins.items() if not n]

    def report(self, waived=None):
        """Text report. `waived` maps (group, bin) to a reason."""
        waived = waived or {}
        lines = []
        for grp, bins in self.goal.items():
            hit = sum(1 for n in bins.values() if n)
            lines.append("%-28s %4d of %4d" % (grp, hit, len(bins)))
            for name, n in bins.items():
                if not n:
                    why = waived.get((grp, name))
                    lines.append("    %s  %s" % ("waived" if why else "HOLE  ", name)
                                 + ("  (%s)" % why if why else ""))
        hit, total = self.totals()
        lines.append("%-28s %4d of %4d" % ("all", hit, total))
        for grp, bins in sorted(self.unplanned.items()):
            for name, n in sorted(bins.items()):
                lines.append("unplanned: %s / %s  (%d)" % (grp, name, n))
        return "\n".join(lines)
