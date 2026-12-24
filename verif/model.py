"""A reference model of the cons64 instruction set.

This is the machine as docs/ARCHITECTURE.md describes it, with none of the
ways the hardware gets there: no pipeline, no memory port, no caches, no
collector. The heap is a set of Python objects, so a pointer is an identity
and never an address, and "collection" is only a question the model can
answer exactly: how many cells can the registers still reach?

Where that document is silent the model says what the hardware was built to
do, so on those points the comparison shows that the hardware is consistent
with itself in every configuration, not that the choice was right. They are
listed in docs/ARCHITECTURE.md under "Details the tables leave out": the
order in which the reasons for a fault are considered, what SVC does in the
secure world, which instructions the timer counts, and how wide the special
registers are.

The testbench in test_cons64.py runs this model one event at a time beside
the hardware and compares everything a program could observe.

One event is whatever happens when a processor is about to execute an
instruction:

    retire   the instruction completed
    kenter   the normal world entered the secure world: SVC, a timer
             interrupt, or a fault. Nothing completed.
    trap     a fault in the secure world. The machine stops.
    halt     HALT. The machine stops.

Several processors: each Core has its own registers; Machine holds what they
share. Everything that happens in one clock cycle happens at once: what a
processor writes to a shared special register in a cycle is not seen by an
instruction another processor completes in that same cycle. So those writes
wait in `pending` until the testbench, having dealt with every event of the
cycle, calls Machine.end_cycle().

Two things about several processors the model cannot decide, because they
depend on which clock cycle something happened in, and the model has no
clock. In both it knows the answers that are possible, takes the hardware's
if it is one of them, and marks the event `adopted`:

  - A processor is interrupted between two instructions. When another
    processor's KICK arrives while an instruction is under way, the hardware
    may already be past the point where it looks. Then that instruction
    completes and the interrupt is taken before the next. If the KICK
    arrived no later than the previous instruction completed, there is no
    choice.
  - Whether the heap is full when two processors allocate in the same few
    cycles. See Machine.oom_certain().
"""

MASK60 = (1 << 60) - 1
PCW = 14
PCMASK = (1 << PCW) - 1
VECTOR = 1

FIXNUM, CONS, NIL, SYMBOL, CODE, SCONS = 0, 1, 2, 3, 4, 5
TAG_NAMES = {0: "fixnum", 1: "cons", 2: "nil", 3: "symbol", 4: "code", 5: "scons"}
POINTERS = (CONS, SCONS)
NIL_WORD = (NIL, 0)

OPS = {
    0x01: "halt", 0x02: "li", 0x03: "lsym", 0x04: "mov", 0x05: "add",
    0x06: "sub", 0x07: "mul", 0x08: "addi", 0x09: "cons", 0x0A: "car",
    0x0B: "cdr", 0x0C: "setcar", 0x0D: "setcdr", 0x0E: "jmp", 0x0F: "jal",
    0x10: "jr", 0x11: "beq", 0x12: "bne", 0x13: "blt", 0x14: "btag",
    0x15: "bntag", 0x16: "gc", 0x17: "lcode", 0x18: "scons", 0x19: "svc",
    0x1A: "eret", 0x1B: "mfs", 0x1C: "mts", 0x1D: "getu", 0x1E: "setu",
    0x1F: "out", 0x20: "xchg",
}
PRIVILEGED = ("halt", "scons", "eret", "mfs", "mts", "getu", "setu", "out")

SP_EPC, SP_CAUSE, SP_KSTATE, SP_TIMER, SP_SECLIMIT, SP_RESERVE = 0, 1, 2, 3, 4, 5
SP_ULIVE, SP_CPU, SP_NCPU, SP_BOOT, SP_KICK, SP_WAIT = 6, 7, 8, 9, 10, 11
SP_NAMES = {0: "epc", 1: "cause", 2: "kstate", 3: "timer", 4: "seclimit",
            5: "reserve", 6: "ulive", 7: "cpu", 8: "ncpu", 9: "boot",
            10: "kick", 11: "wait"}

C_TYPE, C_OOM, C_ILLEGAL, C_JUMP, C_PROT, C_PRIV, C_SVC, C_TIMER = 1, 2, 3, 4, 5, 6, 8, 9
CAUSE_NAMES = {1: "type", 2: "oom", 3: "illegal", 4: "jump", 5: "prot",
               6: "priv", 8: "svc", 9: "timer"}

HALT_WORD = 0x01 << 26


class Cell:
    """A heap cell. `sec` is set for one made by SCONS."""
    __slots__ = ("car", "cdr", "sec", "serial")

    def __init__(self, car, cdr, sec, serial):
        self.car, self.cdr, self.sec, self.serial = car, cdr, sec, serial


class Event:
    """What one step did. `case` names the path taken, for coverage."""
    __slots__ = ("kind", "cause", "op", "case", "world", "pc", "out", "tags",
                 "vals", "adopted", "taken", "wrote_r0")

    def __init__(self, kind, op, world, pc):
        self.kind, self.op, self.world, self.pc = kind, op, world, pc
        self.cause = 0
        self.case = op
        self.out = None
        self.tags = {}
        self.vals = None
        self.adopted = False
        self.taken = None
        self.wrote_r0 = False

    def __repr__(self):
        c = (" cause=%s" % CAUSE_NAMES.get(self.cause, self.cause)) if self.cause else ""
        return "<%s %s @%d %s%s>" % (self.kind, self.case, self.pc,
                                     "normal" if self.world else "secure", c)


def sext(value, bits):
    value &= (1 << bits) - 1
    return value - (1 << bits) if value >> (bits - 1) else value


def signed60(payload):
    return sext(payload, 60)


class Machine:
    """What the processors share: code, heap size, three special registers."""

    def __init__(self, rom, aw, ncpu=1, sec_check=3):
        self.rom = list(rom)
        self.aw = aw
        self.half = 1 << (aw - 1)            # words in one half of the heap
        self.ncpu = ncpu
        self.sec_check = sec_check
        self.kstate = NIL_WORD
        self.seclimit = 1 << PCW             # at reset all code is secure
        self.reserve = 0
        # ULIVE is written by full collections only. A GC instruction is
        # one. An allocation may cause one, or not: that depends on how much
        # garbage there is, which the model does not track. So after a GC
        # instruction the value is known, and after any allocation it is one
        # of a set of values.
        self.ulive = 0
        self.ulive_known = True              # 0 at reset
        self.ulive_maybe = {0}
        self.serial = 0
        self.cores = [Core(self, n) for n in range(ncpu)]
        self.cores[0].started = True
        self.pending = []                    # (cpu, special register, value)
        self.stepped = set()                 # processors with an event this cycle
        # An upper bound on the live cells, so that most allocations need no
        # walk over the heap: the count at the last walk plus cells made since.
        self.live_bound = 0

    # ---- the heap ----
    def roots(self):
        for core in self.cores:
            for word in core.regs:
                yield word
        yield self.kstate

    @staticmethod
    def reach(words):
        """Every cell reachable from `words`."""
        seen = set()
        stack = [w[1] for w in words if w[0] in POINTERS]
        while stack:
            cell = stack.pop()
            if cell in seen:
                continue
            seen.add(cell)
            if cell.car[0] in POINTERS:
                stack.append(cell.car[1])
            if cell.cdr[0] in POINTERS:
                stack.append(cell.cdr[1])
        return seen

    def live(self):
        n = len(self.reach(self.roots()))
        self.live_bound = n
        return n

    def out_of_memory(self, normal_world):
        """Would a cell asked for now be refused? Only after a collection
        that frees all it can, so the question is about live cells alone.
        The normal world is refused while `reserve` words are still free."""
        need = self.reserve if normal_world else 0
        if 2 * self.live_bound + need < self.half:
            return False
        return 2 * self.live() + need >= self.half

    def new_cell(self, car, cdr, sec):
        self.serial += 1
        self.live_bound += 1
        return Cell(car, cdr, sec, self.serial)

    # ---- one clock cycle is over ----
    def oom_certain(self, core, normal_world):
        """With several processors the answer to out_of_memory() can depend
        on cells the others were making, and on a change to RESERVE, in the
        few cycles between the hardware deciding and the instruction
        completing. Returns True or False when it cannot, and None when
        either is possible."""
        slack = 2 * (self.ncpu - 1)
        live = self.live()
        if 2 * (live + slack) + (core.res_hi if normal_world else 0) < self.half:
            return False
        if 2 * (live - slack) + (core.res_lo if normal_world else 0) >= self.half:
            return True
        return None

    def end_cycle(self):
        """Shared special registers written in this cycle take effect. Of two
        writes to one register, the lower-numbered processor's stays."""
        stepped, self.stepped = self.stepped, set()
        if not self.pending:
            return
        asleep = [core for core in self.cores if not core.started]
        for cpu, idx, value in sorted(self.pending, key=lambda p: -p[0]):
            if idx == SP_KSTATE:
                self.kstate = value
            elif idx == SP_SECLIMIT:
                self.seclimit = value[1] & ((1 << (PCW + 1)) - 1)
            elif idx == SP_RESERVE:
                self.reserve = value[1] & ((1 << self.aw) - 1)
                for core in self.cores:
                    core.res_lo = min(core.res_lo, self.reserve)
                    core.res_hi = max(core.res_hi, self.reserve)
            elif idx == SP_KICK:
                for core in self.cores:
                    if core.cpu != cpu:
                        if not core.tpend:
                            # Mid-instruction, unless it completed one in
                            # this very cycle.
                            core.tpend_late = core.cpu not in stepped
                        core.tpend = True
            elif idx == SP_BOOT:
                for core in asleep:
                    core.started = True
                    core.pc = value[1] & PCMASK
        self.pending = []


class Core:
    def __init__(self, machine, cpu):
        self.m = machine
        self.cpu = cpu
        self.regs = [NIL_WORD] * 32          # 0..15 secure, 16..31 normal
        self.pc = 0
        self.ns = 0                          # 1 in the normal world
        self.epc = 0
        self.ecause = 0
        self.timer = 0
        self.tpend = False
        self.tpend_late = False              # set by a KICK during this instruction
        self.res_lo = self.res_hi = 0        # RESERVE during this instruction
        self.started = False
        self.halted = False
        self.trapped = False
        self.cause = 0                       # why the secure world stopped
        self.events = 0

    @property
    def stopped(self):
        return self.halted or self.trapped

    def reg(self, world, r):
        return self.regs[(world << 4) | r]

    def set_reg(self, ev, world, r, word):
        if r == 0:
            ev.wrote_r0 = True               # r0 of either world stays NIL
        else:
            self.regs[(world << 4) | r] = word

    # ---- ways an instruction can end ----
    def _kenter(self, ev, cause, epc):
        ev.kind, ev.cause = "kenter", cause
        self.ns = 0
        self.ecause = cause
        self.epc = epc & PCMASK
        self.pc = VECTOR
        if cause == C_TIMER:
            self.tpend = False
        return ev

    def _fault(self, ev, cause, case=None):
        if case:
            ev.case = case
        if self.ns:
            return self._kenter(ev, cause, self.pc)
        ev.kind, ev.cause = "trap", cause
        self.trapped = True
        self.cause = cause
        return ev

    def _retire(self, ev, pc_next=None, case=None):
        if case:
            ev.case = case
        # The timer counts instructions the normal world completes.
        if self.ns and self.timer != 0:
            if self.timer == 1:
                self.tpend = True
            self.timer -= 1
        self.pc = ((self.pc + 1) if pc_next is None else pc_next) & PCMASK
        return ev

    # ---- one event ----
    def waiting(self):
        """True when the next instruction is a wait with nothing pending:
        the hardware will produce no event until another processor kicks."""
        if self.stopped or not self.started or self.ns:
            return False
        if self.pc >= self.m.seclimit:
            return False
        word = self.m.rom[self.pc]
        return (word >> 26) == 0x1C and ((word >> 22) & 15) == SP_WAIT and not self.tpend

    def peek_op(self):
        return OPS.get(self.m.rom[self.pc] >> 26, "illegal")

    def step(self, oom=None, adopt=None, interrupted=None):
        """Do what the hardware should do next and say what it was.

        `oom`, when not None, tells the model how an allocation ended instead
        of letting it work that out; the testbench uses it with several
        processors, where the answer depends on what the others were doing in
        the same few cycles, and checks separately that it was a possible one.
        `adopt` is the value of a special register whose content the model
        does not predict (ULIVE when no GC instruction has just run).
        `interrupted` says whether the hardware took an interrupt here; it
        is used only when both answers are possible.
        """
        m = self.m
        ns = self.ns
        pc = self.pc
        word = m.rom[pc]
        opc = word >> 26
        op = OPS.get(opc, "illegal")
        ev = Event("retire", op, ns, pc)
        self.events += 1
        m.stepped.add(self.cpu)
        late, self.tpend_late = self.tpend_late, False
        res_lo, res_hi = self.res_lo, self.res_hi
        self.res_lo = self.res_hi = m.reserve

        if ns and self.tpend:
            if late and interrupted is False:
                ev.adopted = True            # it was already under way
            else:
                ev.op = ev.case = "interrupt"
                return self._kenter(ev, C_TIMER, pc)
        # Neither world may execute the other's code.
        if bool(ns) == (pc < m.seclimit):
            return self._fault(ev, C_PROT, "wrong-world-code")
        if ns and op in PRIVILEGED:
            return self._fault(ev, C_PRIV, op + ":priv")

        rd = (word >> 22) & 15
        ra = (word >> 18) & 15
        rb = (word >> 14) & 15
        imm18 = word & 0x3FFFF
        imm14 = word & 0x3FFF
        vd = self.reg(ns, rd)
        va = self.reg(1 if op == "getu" else ns, ra)
        vb = self.reg(ns, rb)
        td, ta, tb = vd[0], va[0], vb[0]
        ev.tags = {"d": td, "a": ta, "b": tb}
        ev.vals = (vd, va, vb)
        may_open_secure = (not ns) or not (m.sec_check & 1)

        if op == "illegal":
            return self._fault(ev, C_ILLEGAL, "illegal:%s" % ("zero" if opc == 0 else "high"))

        if op == "halt":
            ev.kind = "halt"
            self.halted = True
            return ev

        if op == "svc":
            if ns:
                return self._kenter(ev, C_SVC, pc + 1)
            return self._fault(ev, C_ILLEGAL, "svc:secure")

        if op == "eret":
            ev = self._retire(ev, self.epc)
            self.ns = 1
            return ev

        if op == "mfs":
            name = SP_NAMES.get(ra)
            if ra == SP_EPC:
                value = (CODE, self.epc)
            elif ra == SP_CAUSE:
                value = (FIXNUM, self.ecause)
            elif ra == SP_KSTATE:
                value = m.kstate
            elif ra == SP_TIMER:
                value = (FIXNUM, self.timer)
            elif ra == SP_SECLIMIT:
                value = (FIXNUM, m.seclimit)
            elif ra == SP_RESERVE:
                value = (FIXNUM, m.reserve)
            elif ra == SP_ULIVE:
                possible = (adopt is not None and adopt[0] == FIXNUM and
                            (adopt[1] in m.ulive_maybe if m.ncpu == 1
                             else adopt[1] <= m.half // 2))
                if possible and not m.ulive_known:
                    value = adopt
                    ev.adopted = True
                    if m.ncpu == 1:          # nothing collects until the next CONS
                        m.ulive, m.ulive_known, m.ulive_maybe = adopt[1], True, {adopt[1]}
                else:
                    value = (FIXNUM, m.ulive)
            elif ra == SP_CPU:
                value = (FIXNUM, self.cpu)
            elif ra == SP_NCPU:
                value = (FIXNUM, m.ncpu)
            else:
                return self._fault(ev, C_ILLEGAL, "mfs:illegal")
            self.set_reg(ev, ns, rd, value)
            return self._retire(ev, case="mfs:" + name)

        if op == "mts":
            name = SP_NAMES.get(rd)
            if rd == SP_WAIT:
                if not self.tpend:
                    # Nothing to wake it. The testbench gets here only if
                    # the hardware went on regardless.
                    ev.kind = "asleep"
                    return ev
                self.tpend = False
                return self._retire(ev, case="mts:wait")
            if rd in (SP_EPC, SP_BOOT):
                if ta != CODE:
                    return self._fault(ev, C_TYPE, "mts:%s:type" % name)
            elif rd in (SP_TIMER, SP_SECLIMIT, SP_RESERVE):
                if ta != FIXNUM:
                    return self._fault(ev, C_TYPE, "mts:%s:type" % name)
            elif rd not in (SP_KSTATE, SP_KICK):
                return self._fault(ev, C_ILLEGAL, "mts:illegal")
            ev = self._retire(ev, case="mts:" + name)
            if rd == SP_EPC:
                self.epc = va[1] & PCMASK
            elif rd == SP_TIMER:
                self.timer = va[1] & 0xFFFFFFFF
                self.tpend = False
            else:
                m.pending.append((self.cpu, rd, va))
            return ev

        if op == "getu":
            self.set_reg(ev, 0, rd, va)
            return self._retire(ev)
        if op == "setu":
            self.set_reg(ev, 1, rd, va)
            return self._retire(ev)
        if op == "out":
            ev.out = va
            return self._retire(ev)

        if op == "li":
            self.set_reg(ev, ns, rd, (FIXNUM, sext(imm18, 18) & MASK60))
            return self._retire(ev)
        if op == "lsym":
            self.set_reg(ev, ns, rd, (SYMBOL, imm18))
            return self._retire(ev)
        if op == "mov":
            self.set_reg(ev, ns, rd, va)
            return self._retire(ev)

        if op in ("add", "sub", "mul"):
            if ta != FIXNUM or tb != FIXNUM:
                return self._fault(ev, C_TYPE, op + ":type")
            if op == "add":
                r = va[1] + vb[1]
            elif op == "sub":
                r = va[1] - vb[1]
            else:
                r = va[1] * vb[1]
            self.set_reg(ev, ns, rd, (FIXNUM, r & MASK60))
            return self._retire(ev)
        if op == "addi":
            if ta != FIXNUM:
                return self._fault(ev, C_TYPE, "addi:type")
            self.set_reg(ev, ns, rd, (FIXNUM, (va[1] + sext(imm14, 14)) & MASK60))
            return self._retire(ev)

        if op in ("cons", "scons"):
            # If this allocation has to collect first, that collection is
            # a full one and counts what the normal world holds now.
            m.ulive_known = False
            m.ulive_maybe.add(len(m.reach(self.regs[17:32])))
            if oom is None:
                full = m.out_of_memory(bool(ns))
            else:
                self.res_lo, self.res_hi = res_lo, res_hi
                full = m.oom_certain(self, bool(ns))
                self.res_lo = self.res_hi = m.reserve
                if full is None:
                    full = oom
                    ev.adopted = True
            if full:
                return self._fault(ev, C_OOM, op + ":oom")
            cell = m.new_cell(va, vb, op == "scons")
            self.set_reg(ev, ns, rd, (SCONS if op == "scons" else CONS, cell))
            return self._retire(ev)

        if op in ("car", "cdr"):
            if ta == NIL:
                self.set_reg(ev, ns, rd, NIL_WORD)
                return self._retire(ev, case=op + ":nil")
            if ta == CONS or (ta == SCONS and may_open_secure):
                cell = va[1]
                value = cell.car if op == "car" else cell.cdr
                if ns and cell.sec and (m.sec_check & 2):
                    # Only reachable with the core's check off: the memory
                    # refuses, whatever the pointer's tag says.
                    return self._fault(ev, C_PROT, op + ":prot-memory")
                self.set_reg(ev, ns, rd, value)
                ev.tags["loaded"] = value[0]
                return self._retire(ev, case="%s:%s" % (op, TAG_NAMES[ta]))
            if ta == SCONS:
                return self._fault(ev, C_PROT, op + ":prot")
            return self._fault(ev, C_TYPE, op + ":type")

        if op in ("setcar", "setcdr"):
            if td == CONS or (td == SCONS and may_open_secure):
                cell = vd[1]
                if ns and cell.sec and (m.sec_check & 2):
                    return self._fault(ev, C_PROT, op + ":prot-memory")
                if op == "setcar":
                    cell.car = va
                else:
                    cell.cdr = va
                return self._retire(ev, case="%s:%s" % (op, TAG_NAMES[td]))
            if td == SCONS:
                return self._fault(ev, C_PROT, op + ":prot")
            return self._fault(ev, C_TYPE, op + ":type")

        if op == "xchg":
            if ta == CONS or (ta == SCONS and may_open_secure):
                cell = va[1]
                if ns and cell.sec and (m.sec_check & 2):
                    return self._fault(ev, C_PROT, "xchg:prot-memory")
                old = cell.car
                cell.car = vd
                self.set_reg(ev, ns, rd, old)
                ev.tags["loaded"] = old[0]
                return self._retire(ev, case="xchg:" + TAG_NAMES[ta])
            if ta == SCONS:
                return self._fault(ev, C_PROT, "xchg:prot")
            return self._fault(ev, C_TYPE, "xchg:type")

        if op == "jmp":
            ev.taken = True
            return self._retire(ev, imm18 & PCMASK)
        if op == "jal":
            self.set_reg(ev, ns, rd, (CODE, (pc + 1) & PCMASK))
            ev.taken = True
            return self._retire(ev, imm18 & PCMASK)
        if op == "lcode":
            self.set_reg(ev, ns, rd, (CODE, imm18 & PCMASK))
            return self._retire(ev)
        if op == "jr":
            if ta != CODE:
                return self._fault(ev, C_JUMP, "jr:jump")
            ev.taken = True
            return self._retire(ev, va[1] & PCMASK)

        if op in ("beq", "bne"):
            same = (td == ta) and (vd[1] is va[1] if td in POINTERS else vd[1] == va[1])
            ev.taken = (same == (op == "beq"))
            if td != ta:
                kind = "tags-differ"
            elif td in POINTERS:
                kind = "same-cell" if same else "two-cells"
            else:
                kind = "equal" if same else "unequal"
            return self._retire(ev, (imm14 & PCMASK) if ev.taken else None,
                                case="%s:%s" % (op, kind))
        if op == "blt":
            if td != FIXNUM or ta != FIXNUM:
                return self._fault(ev, C_TYPE, "blt:type")
            ev.taken = signed60(vd[1]) < signed60(va[1])
            return self._retire(ev, (imm14 & PCMASK) if ev.taken else None)
        if op in ("btag", "bntag"):
            ev.taken = ((td == ra) == (op == "btag"))
            return self._retire(ev, (imm14 & PCMASK) if ev.taken else None)

        if op == "gc":
            m.ulive = len(m.reach(self.regs[17:32]))
            m.ulive_known = m.ncpu == 1      # another processor may collect
            m.ulive_maybe = {m.ulive}
            ev.tags["ulive"] = m.ulive
            m.live()
            return self._retire(ev)

        raise AssertionError("unhandled opcode %s" % op)
