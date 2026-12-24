"""cocotb testbench for cons64: random programs checked against model.py.

For each seed: generate a program (gen.py), load it into the code ROM, reset
the machine, and then follow the hardware one clock cycle at a time. Every
time a processor completes an instruction, enters the kernel, faults or
halts, the reference model is made to take the same step, and on the next
cycle everything a program could observe is compared:

    the kind of event, and the cause of a kernel entry or fault
    the program counter and the world
    all 32 registers of the processor: tag, and value if it is not a pointer
    pointers: two registers hold the same pointer in the hardware exactly
        when they refer to the same cell in the model. This is what EQ
        tests, and it needs no knowledge of where the collector has moved
        anything.
    epc, cause, timer, the pending interrupt, kstate, seclimit, reserve
    the console

Contents of the heap are compared when they are loaded into a register, and
also directly, cell by cell from the registers down, whenever the collector
is idle and the machine is built without caches (with caches the newest
copy of a word can be in any of three places). The mark that makes a cell
secure is compared at the same time.

Settings come from the environment; run.py sets them:

    C64_PARAMS   JSON: AW, NCPU, CACHE, CONCURRENT, GC_EAGER, SEC_CHECK,
                 and GEN, a style for the generator
    C64_SEED     first seed          C64_COUNT    how many programs
    C64_MAXCYC   clock cycles for one program
    C64_OUT      where to write the result (coverage, one line per program)
    C64_FAILDIR  where to put the program and the trace of a failure
    C64_ASM      run this assembly file instead of generated programs
"""
import json
import os
import sys

import cocotb
from cocotb.clock import Clock
from cocotb.triggers import FallingEdge

HERE = os.path.dirname(os.path.abspath(__file__))
sys.path.insert(0, HERE)
sys.path.insert(0, os.path.join(os.path.dirname(HERE), "tools"))

import asm      # noqa: E402
import cover    # noqa: E402
import gen      # noqa: E402
import model    # noqa: E402
from model import MASK60, POINTERS  # noqa: E402

S_FETCH, S_EXEC, S_LOAD, S_CONS2, S_GCWAIT, S_GCCHK = 0, 1, 2, 3, 4, 5
S_HALT, S_TRAP, S_BAR, S_GCIDLE, S_PARK, S_XW = 6, 7, 8, 9, 10, 11
G_IDLE, G_ROOT, G_FWD, G_WRDEST, G_SCAN2 = 0, 1, 2, 7, 10
C_IDLE, C_FILL = 0, 3            # states of a cache level
D_MEM = 1                        # the collector's result goes back to the heap
# States a processor is in only part of the way through an instruction.
MID_STATES = (S_LOAD, S_CONS2, S_GCWAIT, S_GCCHK, S_BAR, S_GCIDLE, S_XW, S_HALT)
FIRST_ACCESS = {"car": "car", "cdr": "cdr", "xchg": "xchg read", "setcar": "setcar",
                "setcdr": "setcdr", "cons": "cons car", "scons": "scons car"}
ROM_WORDS = 1 << model.PCW
# Cycles a processor that should be running may go without completing
# anything. With one processor the longest seen is about 10,000, a
# collection behind the slowest caches. With three, the slowest caches and a
# collection started at every allocation (GC_EAGER, a setting for testing),
# one CONS waited 20,341 cycles while another processor kept allocating.
# The limit is not far above that on purpose: when collection requests were
# not served in turn, a GC instruction waited 52,924.
WATCHDOG = 30000
WHY = ["no room", "gc instruction", "background"]
WATCH = int(os.environ.get("C64_WATCH", "0"))


class Mismatch(Exception):
    pass


def split(value):
    return (value >> 60, value & MASK60)


def show(word):
    tag, payload = word
    name = model.TAG_NAMES.get(tag, "tag%d" % tag)
    if tag in POINTERS and not isinstance(payload, int):
        return "%s#%d" % (name, payload.serial)
    return "%s:%d" % (name, payload)


class Bench:
    """Handles into the design, kept from one program to the next."""

    def __init__(self, dut, params):
        self.dut = dut
        self.p = params
        self.ncpu = params["NCPU"]
        self.aw = params["AW"]
        self.cores = [dut.g_cpu[i].core for i in range(self.ncpu)]
        self.regs = [[c.regs[k] for k in range(32)] for c in self.cores]
        self.gc = dut.gc
        self.caches = []
        if params["CACHE"]:
            ms = dut.memsys.g_cache
            self.caches = [("L1", ms.l1), ("L2", ms.l2), ("L3", ms.l3)]
            self.predictor = ms.predictor
        self.rom_image = [None] * ROM_WORDS
        self.cov = cover.Coverage()

    async def load(self, words):
        """Put a program in the ROM and reset the machine."""
        dut = self.dut
        dut.rst.value = 1
        image = words + [model.HALT_WORD] * (ROM_WORDS - len(words))
        for i, word in enumerate(image):
            if self.rom_image[i] != word:
                dut.rom[i].value = word
                self.rom_image[i] = word
        for _ in range(3):
            await FallingEdge(dut.clk)
        dut.rst.value = 0
        return image


class Run:
    """One program, followed to its end."""

    def __init__(self, bench, image, maxcyc):
        self.b = bench
        self.dut = bench.dut
        self.cov = bench.cov
        self.ncpu = bench.ncpu
        self.maxcyc = maxcyc
        self.m = model.Machine(image, bench.aw, self.ncpu, bench.p["SEC_CHECK"])
        self.trace = []
        self.cycle = 0
        self.events = 0
        self.dirty = set()
        self.idle = [0] * self.ncpu
        self.last_class = [None] * self.ncpu
        self.since_eret = [0] * self.ncpu
        self.prev_state = [None] * self.ncpu
        self.stall_run = [0] * self.ncpu
        self.prev_gc = G_IDLE
        self.gc_busy = False
        self.crowded = 0
        self.deep_due = False
        self.deep_checks = 0
        self.longest_gap = 0
        self.gc_full = False
        self.last_op = [None] * self.ncpu     # what each processor completed last
        self.acc = [None] * self.ncpu         # its request at the heap port, if it has one
        self.fill = None                      # the request L1 is fetching a line for
        self.pf_check = None                  # a request L1 answered last cycle
        self.held = [False] * self.ncpu

    # ---- comparing ----
    def fail(self, text):
        raise Mismatch("cycle %d: %s" % (self.cycle, text))

    def read(self, handle, what):
        try:
            return int(handle.value)
        except ValueError:
            self.fail("%s is not a number (%s)" % (what, handle.value))

    def word(self, mw, value, where, ptrs):
        tag, payload = split(value)
        if tag != mw[0]:
            self.fail("%s: hardware %s, model %s" % (where, show((tag, payload)), show(mw)))
        if tag in POINTERS:
            ptrs.append((mw[1], payload, where))
        elif payload != mw[1]:
            self.fail("%s: hardware %s, model %s" % (where, show((tag, payload)), show(mw)))

    def compare(self, full):
        """Compare the processors in `full` completely, and the pointers of
        all of them."""
        m, b = self.m, self.b
        ptrs = []
        for i in range(self.ncpu):
            mc, h = m.cores[i], b.cores[i]
            complete = i in full
            regs = b.regs[i]
            for k in range(32):
                mw = mc.regs[k]
                if complete or mw[0] in POINTERS:
                    self.word(mw, self.read(regs[k], "r%d" % k), "cpu%d %s r%d" % (
                        i, "normal" if k >= 16 else "secure", k & 15), ptrs)
            if not complete:
                continue
            for name, want in (("pc", mc.pc), ("ns", mc.ns), ("epc", mc.epc),
                               ("ecause", mc.ecause), ("timer", mc.timer),
                               ("tpend", int(mc.tpend)), ("seclimit", m.seclimit),
                               ("reserve_r", m.reserve), ("cause", mc.cause)):
                got = self.read(getattr(h, name), name)
                if got != want:
                    self.fail("cpu%d %s: hardware %d, model %d" % (i, name, got, want))
            self.word(m.kstate, self.read(h.kstate, "kstate"), "cpu%d kstate" % i, ptrs)
        if 0 not in full:
            self.word(m.kstate, self.read(b.cores[0].kstate, "kstate"), "kstate", ptrs)
        # Same cell in the model <=> same address in the hardware.
        at, cell_at = {}, {}
        limit = 1 << self.b.aw
        for cell, addr, where in ptrs:
            if addr >= limit or addr & 1:
                self.fail("%s: %d is not the address of a cell" % (where, addr))
            if at.setdefault(cell, (addr, where))[0] != addr:
                self.fail("%s and %s are one cell in the model, two addresses (%d, %d) in "
                          "the hardware" % (where, at[cell][1], addr, at[cell][0]))
            if cell_at.setdefault(addr, (cell, where))[0] is not cell:
                self.fail("%s and %s are two cells in the model, one address (%d) in the "
                          "hardware" % (where, cell_at[addr][1], addr))
        return at

    def deep(self):
        """Compare the heap itself, from the registers down."""
        at = self.compare(set(range(self.ncpu)))
        mem, sec_map = self.dut.memsys.mem, self.dut.sec_map
        ideal = not self.b.p["CACHE"]
        todo = list(at.items())
        seen = dict(at)
        while todo:
            cell, (addr, where) = todo.pop()
            sec = self.read(sec_map[addr >> 1], "secure mark")
            if sec != int(cell.sec):
                self.fail("cell at %d (from %s): secure mark is %d, model says %d" % (
                    addr, where, sec, int(cell.sec)))
            if not ideal:
                continue
            for off, mw, part in ((0, cell.car, "car"), (1, cell.cdr, "cdr")):
                found = []
                self.word(mw, self.read(mem[addr + off], "heap word"),
                          "%s of cell at %d (from %s)" % (part, addr, where), found)
                for sub, sub_addr, sub_where in found:
                    known = seen.get(sub)
                    if known is None:
                        seen[sub] = (sub_addr, sub_where)
                        todo.append((sub, (sub_addr, sub_where)))
                    elif known[0] != sub_addr:
                        self.fail("%s: cell is at %d here and at %d from %s" % (
                            sub_where, sub_addr, known[0], known[1]))
        by_addr = {}
        for cell, (addr, where) in seen.items():
            if by_addr.setdefault(addr, cell) is not cell:
                self.fail("two cells of the model share address %d (%s)" % (addr, where))
        self.deep_checks += 1

    # ---- one event ----
    def event(self, i, kind, h, out_valid):
        m, cov = self.m, self.cov
        mc = m.cores[i]
        if not mc.started or mc.stopped:
            self.fail("cpu%d: the hardware %s, but the model says this processor %s" % (
                i, kind, "has stopped" if mc.stopped else "has not started"))
        word = m.rom[mc.pc]
        adopt = None
        if not m.ulive_known and (word >> 26) == 0x1B and ((word >> 18) & 15) == model.SP_ULIVE:
            adopt = split(self.read(h.rd_wdata, "rd_wdata"))
        cause = 0
        if kind == "kenter":
            cause = self.read(h.kcause, "kcause")
        elif kind == "trap":
            cause = self.read(h.trap_cause, "trap_cause")
        oom = (cause == model.C_OOM) if self.ncpu > 1 else None
        before = (mc.timer, mc.tpend, mc.ns)
        ev = mc.step(oom=oom, adopt=adopt, interrupted=(cause == model.C_TIMER))
        self.trace.append((self.cycle, i, ev))
        if len(self.trace) > 400:
            del self.trace[:200]
        if ev.kind != kind:
            self.fail("cpu%d at %d: the hardware %s%s, the model says %r" % (
                i, ev.pc, kind, " (%s)" % model.CAUSE_NAMES.get(cause, cause) if cause else "", ev))
        if cause != ev.cause:
            self.fail("cpu%d at %d: cause %d in the hardware, %r in the model" % (
                i, ev.pc, cause, ev))
        if ev.out is not None:
            if not (out_valid >> i) & 1:
                self.fail("cpu%d at %d: OUT sent nothing" % (i, ev.pc))
            data = (self.read(self.dut.out_data, "out_data") >> (64 * i)) & ((1 << 64) - 1)
            self.word(ev.out, data, "cpu%d console" % i, [])
        elif (out_valid >> i) & 1:
            self.fail("cpu%d at %d: console output from %r" % (i, ev.pc, ev))
        self.events += 1
        self.longest_gap = max(self.longest_gap, self.idle[i])
        self.idle[i] = 0
        self.dirty.add(i)
        self.cover_event(i, ev, word, before)
        return ev

    def cover_event(self, i, ev, word, before):
        cov = self.cov
        timer, tpend, ns = before
        w = "N" if ev.world else "S"
        t = cover.TAGS
        cov.hit("instruction", "%s %s" % (w, ev.case))
        if ev.case not in ("interrupt", "wrong-world-code"):
            # the instruction was decoded
            cov.hit("opcode value", "0x%02X" % (word >> 26))
            for field, shift in (("d", 22), ("a", 18), ("b", 14)):
                if field in cover.USES.get(ev.op, ""):
                    cov.hit("register field", "r%s r%d" % (field, (word >> shift) & 15))
            cov.hit("instruction in core state", "%s in EXEC" % ev.op)
            if not self.gc_busy:
                cov.hit("instruction and collector", "%s with the collector idle" % ev.op)
            elif not self.gc_full:
                cov.hit("instruction and collector", "%s during a background collection" % ev.op)
            else:
                cov.hit("instruction and collector", "%s as its own collection ends" % ev.op)
            if i:
                cov.hit("instruction on another processor", ev.op)
        self.last_op[i] = "entry" if ev.kind == "kenter" else ev.op
        if ev.cause:
            cov.hit("cause", "%s %s" % (w, model.CAUSE_NAMES[ev.cause]))
        if ev.kind == "retire":
            cov.hit("processor", "cpu%d %s" % (i, w))
        op, tags = ev.op, ev.tags
        if ev.taken is not None and op in ("beq", "bne", "blt", "btag", "bntag"):
            cov.hit("branch", "%s %s %s" % (w, op, "taken" if ev.taken else "not-taken"))
        if tags:
            td, ta, tb = t[tags["d"]], t[tags["a"]], t[tags["b"]]
            vd, va, vb = ev.vals
            done = ev.kind == "retire"
            if op in ("add", "sub", "mul"):
                cov.hit("arithmetic operands", "%s %s %s" % (op, ta, tb))
                if done:
                    a, b = model.signed60(va[1]), model.signed60(vb[1])
                    exact = a + b if op == "add" else a - b if op == "sub" else a * b
                    fits = -(1 << 59) <= exact < (1 << 59)
                    cov.hit("numbers", "%s %s" % (op, "fits" if fits else "wraps"))
                    if model.signed60(exact & MASK60) < 0:
                        cov.hit("numbers", "%s negative result" % op)
            elif op == "addi":
                cov.hit("addi operand", ta)
                imm = model.sext(word & 0x3FFF, 14)
                cov.hit("numbers", "addi " + ("negative" if imm < 0 else "positive" if imm else "zero"))
                if imm in (8191, -8192):
                    cov.hit("numbers", "addi " + ("largest" if imm > 0 else "smallest"))
            elif op == "li":
                imm = model.sext(word & 0x3FFFF, 18)
                cov.hit("numbers", "li " + ("negative" if imm < 0 else "positive" if imm else "zero"))
                if imm in (131071, -131072):
                    cov.hit("numbers", "li " + ("largest" if imm > 0 else "smallest"))
            elif op == "lsym":
                if word & 0x3FFFF == 0x3FFFF:
                    cov.hit("numbers", "lsym largest")
            elif op == "blt":
                cov.hit("blt operands", "%s %s" % (td, ta))
                if done:
                    a, b = model.signed60(vd[1]), model.signed60(va[1])
                    if a == b:
                        cov.hit("numbers", "blt equal")
                    if (a < 0) == (b < 0):
                        cov.hit("numbers", "blt %s %s" % (
                            "neg<neg" if a < 0 else "pos<pos", "taken" if ev.taken else "not-taken"))
                    else:
                        cov.hit("numbers", "blt neg<pos taken" if a < 0 else "blt pos<neg not-taken")
            elif op == "jr":
                cov.hit("jr operand", "%s %s" % (w, ta))
            elif op in ("car", "cdr"):
                cov.hit("cell operand", "%s %s %s" % (w, op, ta))
            elif op in ("setcar", "setcdr"):
                cov.hit("cell operand", "%s %s %s" % (w, op, td))
                if done:
                    cov.hit("word written to a cell", "%s %s" % (op, ta))
            elif op == "xchg":
                cov.hit("cell operand", "%s xchg %s" % (w, ta))
                if done:
                    cov.hit("word written to a cell", "xchg %s" % td)
            elif op in ("cons", "scons") and done:
                cov.hit("word written to a cell", "%s car %s" % (op, ta))
                cov.hit("word written to a cell", "%s cdr %s" % (op, tb))
            elif op in ("btag", "bntag"):
                lit = (word >> 18) & 15
                cov.hit("tag test", "%s %s is-%s" % (op, td, t[lit] if lit < 6 else "other"))
            elif op == "mts":
                name = model.SP_NAMES.get((word >> 22) & 15)
                if name in cover.WRITE_SPECIALS:
                    cov.hit("special register written", "%s %s" % (name, ta))
                if name == "timer" and done:
                    if tpend:
                        cov.hit("timer", "timer set while an interrupt is pending")
                    if va[1] & 0xFFFFFFFF == 0:
                        cov.hit("timer", "timer switched off")
            elif op == "mov":
                cov.hit("word moved", "%s mov %s" % (w, ta))
            elif op in ("getu", "setu", "out"):
                cov.hit("word moved", "%s %s" % (op, ta))
            elif op == "eret" and timer == 0:
                cov.hit("timer", "eret with the timer off")
            if "loaded" in tags:
                cov.hit("word read from a cell", "%s %s" % (op, t[tags["loaded"]]))
            if ev.wrote_r0 and done:
                cov.hit("r0 as destination", op)
        # the timer, and the ways into the kernel
        if ev.kind == "kenter":
            if ev.cause == model.C_TIMER:
                n = self.since_eret[i]
                cov.hit("timer", "interrupt before the first instruction" if n == 0 else
                        "interrupt after 1 instruction" if n == 1 else
                        "interrupt after 2 to 9" if n < 10 else "interrupt after 10 or more")
            elif timer:
                cov.hit("timer", "svc with the timer running" if ev.cause == model.C_SVC
                        else "fault with the timer running")
        elif ev.kind == "retire":
            if op == "eret":
                self.since_eret[i] = 0
            elif ns:
                self.since_eret[i] += 1
            if ev.case == "mts:wait":
                cov.hit("sharing", "woken")
        cls = cover.event_class(ev)
        if cls:
            if self.last_class[i]:
                cov.hit("consecutive", "%s then %s" % (self.last_class[i], cls))
            self.last_class[i] = cls
            if self.gc_busy:
                cov.hit("while collecting", cls)
                if cls == "entry":
                    cov.hit("while collecting", "entry by timer" if ev.cause == model.C_TIMER
                            else "entry by svc" if ev.cause == model.C_SVC else "entry by fault")

    # ---- what the hardware is doing, for coverage ----
    def sample(self, states, stalls, gstate):
        cov, b, dut = self.cov, self.b, self.dut
        if self.gc_busy:
            full = self.gc_full
            cov.hit("collector state", "%s %s" % ("full" if full else "background",
                                                cover.GC_STATES[gstate]))
            if gstate == G_WRDEST:
                cov.hit("collector work", ("word back to a register", "word back to the heap",
                                           "word to a waiting processor", "?")[
                    self.read(b.gc.dest, "gc.dest")])
            elif gstate in (G_FWD, G_SCAN2):
                cov.hit("collector work", ("scans the next word", "chases a cdr",
                                           "serves a load", "?")[self.read(b.gc.kind, "gc.kind")])
            if self.prev_gc == G_IDLE:
                cov.hit("collector work", "crowded at the start" if self.crowded
                        else "not crowded at the start")
        else:
            self.crowded = self.read(b.gc.crowded, "gc.crowded")
        self.prev_gc = gstate

        for i, state in enumerate(states):
            h = b.cores[i]
            cov.hit("core state", cover.CORE_STATES[state])
            prev = self.prev_state[i]
            if state != prev:
                opn = None
                if state in MID_STATES:
                    opn = model.OPS.get(self.read(h.op, "op"), "illegal")
                    cov.hit("instruction in core state", "%s in %s" % (
                        opn, cover.CORE_STATES[state]))
                elif state == S_FETCH:
                    cov.hit("instruction in core state", "%s then FETCH" % (
                        self.last_op[i] or "boot"))
                if state == S_GCWAIT:
                    why = WHY[self.read(h.gc_why, "gc_why") % 3]
                    cov.hit("collection", "%s %s" % ("N" if self.m.cores[i].ns else "S", why))
                    cov.hit("instruction and collector", "%s asks: %s" % (opn, why))
                    if self.ncpu == 1:
                        cov.hit("collection start", "%s starts at once" % opn)
                    if i:
                        cov.hit("sharing", "asked by a processor other than 0")
                elif state == S_BAR:
                    cov.hit("read barrier", opn)
                elif state == S_GCIDLE:
                    cov.hit("collector work", "program waits for a background collection to end")
                self.prev_state[i] = state
            if state == S_EXEC and self.gc_busy and self.read(h.pacing, "pacing"):
                cov.hit("collector work", "program waits for it to catch up")
                cov.hit("instruction and collector", "%s made to wait for the collector to "
                        "catch up" % model.OPS.get(self.read(h.op, "op"), "illegal"))
            if stalls[i]:
                self.stall_run[i] += 1
            elif self.stall_run[i]:
                n = self.stall_run[i]
                cov.hit("cache", "wait 1 cycle" if n == 1 else "wait 2 to 7" if n < 8 else
                        "wait 8 to 39" if n < 40 else "wait 40 or more")
                self.stall_run[i] = 0

        levels = []
        for name, cache in b.caches:
            levels.append(self.read(cache.state, "cache state"))
            cov.hit("cache state", "%s %s" % (name, cover.CACHE_STATES[levels[-1]]))
        c_any = self.read(dut.c_any, "c_any")
        if c_any and self.read(dut.g_rq, "g_rq"):
            cov.hit("cache", "collector made to wait by the program")
        c_rq = self.read(dut.c_rq, "c_rq")
        self.sample_port(states, levels, c_any, c_rq)

        if self.ncpu > 1:
            if c_any and not self.read(dut.mem_stall, "mem_stall"):
                cov.hit("processor", "cpu%d served" % self.read(dut.sel, "sel"))
            if c_rq and self.read(dut.elig, "elig") and self.read(dut.g_first, "g_first"):
                cov.hit("sharing", "collector goes first")
            cst = self.read(dut.cst, "cst")
            if cst == 1:
                cov.hit("sharing", "others told to stop for a collection")
            asking = self.read(dut.gc_start, "gc_start")
            if asking & (asking - 1):
                cov.hit("sharing", "two ask for a collection together")
            if asking:
                # which instruction is asking, and how its collection starts
                starting = self.read(dut.start_now, "start_now")
                first = self.read(dut.asker, "asker")
                for i in range(self.ncpu):
                    if not (asking >> i) & 1:
                        continue
                    opn = model.OPS.get(self.read(b.cores[i].op, "op"), "illegal")
                    if i != first:
                        if cst == 0:
                            cov.hit("collection start", "%s asks together with another "
                                    "and waits" % opn)
                    elif starting:
                        cov.hit("collection start", "%s starts %s" % (
                            opn, "after the others have stopped" if cst == 1 else "at once"))
            # the instruction a processor is stopped in front of
            hold = self.read(dut.hold, "hold")
            for i, state in enumerate(states):
                now = bool((hold >> i) & 1) and state == S_EXEC
                if now and not self.held[i]:
                    cov.hit("held before an instruction",
                            model.OPS.get(self.read(b.cores[i].op, "op"), "illegal"))
                self.held[i] = now

    def blocked_by(self, i):
        """Why the port will not take processor i's request whoever's turn
        it is. Another processor's half-made cell is checked first, so that
        an exchange is only named when nothing else explains the wait."""
        dut = self.dut
        if (self.read(dut.c_alloc, "c_alloc") >> i) & 1 and \
                self.read(dut.alloc_busy, "alloc_busy") and \
                self.read(dut.alloc_owner, "alloc_owner") != i:
            return "another's cell"
        return "another's exchange"

    def sample_port(self, states, levels, c_any, c_rq):
        """Follow each processor's request to the heap from the cycle it is
        made to the cycle it is accepted: which instruction it belongs to,
        what it waited for at the port, where its line was found, and what
        the stride predictor made of it."""
        cov, b, dut = self.cov, self.b, self.dut
        if self.pf_check:
            # A request L1 answered at once last cycle. The count of
            # prefetched lines that were used goes up as it is answered.
            kind, before = self.pf_check
            cov.hit("access served from", "%s from %s" % (
                kind, "a prefetched line" if self.read(dut.pf_used, "pf_used") != before
                else "L1"))
            self.pf_check = None
        sel = self.read(dut.sel, "sel") if c_any else -1
        stalled = bool(self.read(dut.mem_stall, "mem_stall")) if c_any and levels else False
        if levels:
            # A request that L1 does not hold stalls with L1 idle, and L1
            # leaves idle to fetch its line. Whatever L2 and L3 fetch while
            # L1 is fetching is for that request.
            if levels[0] == C_IDLE:
                self.fill = None
            elif levels[0] == C_FILL and self.fill is not None:
                depth = 3 if levels[1] == C_FILL and levels[2] == C_FILL else \
                    2 if levels[1] == C_FILL else 1
                self.fill["depth"] = max(self.fill["depth"], depth)
        if not c_rq:
            if any(self.acc):
                self.acc = [None] * self.ncpu
            return
        elig = None
        for i in range(self.ncpu):
            if not (c_rq >> i) & 1:
                self.acc[i] = None           # no request, or one withdrawn
                continue
            a = self.acc[i]
            if a is None:
                opn = model.OPS.get(self.read(b.cores[i].op, "op"), "illegal")
                kind = "%s cdr" % opn if states[i] == S_CONS2 else \
                    "xchg write" if states[i] == S_XW else FIRST_ACCESS.get(opn, opn)
                a = self.acc[i] = {"kind": kind, "waits": set(), "depth": 0}
            kind = a["kind"]
            if sel != i:
                if elig is None:
                    elig = self.read(dut.elig, "elig")
                if not (elig >> i) & 1:
                    why = self.blocked_by(i)
                    a["waits"].add(why)
                    cov.hit("sharing", "waits for another's exchange" if why.endswith("exchange")
                            else "waits for another's cell to be finished")
                elif c_any:
                    a["waits"].add("another processor's turn")
                else:
                    a["waits"].add("the collector")
                continue
            if stalled:
                if levels[0] == C_IDLE:
                    self.fill = a            # L1 does not have its line
                continue
            # accepted this cycle
            self.acc[i] = None
            for why in a["waits"]:
                cov.hit("access at the heap port", "%s waits for %s" % (kind, why))
            if not a["waits"]:
                cov.hit("access at the heap port", "%s served at once" % kind)
            write = kind in cover.WRITES
            if write and self.gc_busy and self.read(b.gc.amode, "amode") and \
                    self.read(b.gc.dest, "dest") == D_MEM and \
                    self.read(b.gc.dest_addr, "dest_addr") == self.read(dut.m_addr, "m_addr"):
                cov.hit("instruction and collector",
                        "%s to the word a collector step is working on" % kind)
            if not levels:
                continue
            if a["depth"]:
                cov.hit("access served from", "%s from %s" % (
                    kind, cover.SERVED_FROM[a["depth"] + 1]))
            else:
                self.pf_check = (kind, self.read(dut.pf_used, "pf_used"))
            p = b.predictor
            if not self.read(p.match, "match"):
                seen = "starts a stream"
            elif not self.read(p.moved, "moved"):
                seen = "same address again"
            elif self.read(p.same, "same"):
                seen = "repeats its step"
            else:
                seen = "changes its step"
            cov.hit("access and predictor", "%s %s" % (kind, seen))
            if self.read(p.fire, "fire"):
                cov.hit("access and predictor", "%s fires a prefetch" % kind)

    def cover_shared(self):
        """Shared writes of this cycle, before they take effect."""
        m, cov = self.m, self.cov
        if len(m.pending) > 1:
            cov.hit("sharing", "two write shared registers together")
        for cpu, idx, _ in m.pending:
            if idx == model.SP_KICK:
                for core in m.cores:
                    if core.cpu == cpu or not core.started or core.stopped:
                        continue
                    if core.tpend:
                        cov.hit("sharing", "interrupted twice before taking it")
                    cov.hit("sharing", "interrupted while asleep" if core.waiting() else
                            "interrupted in the normal world" if core.ns else
                            "interrupted in the secure world")
            elif idx == model.SP_BOOT and any(not c.started for c in m.cores):
                cov.hit("sharing", "started by boot")

    def snapshot(self, i):
        """Log what the machine is doing: C64_WATCH=N asks for this when a
        processor has completed nothing for N cycles."""
        dut, b = self.dut, self.b
        text = ["cycle %d: cpu%d at %d has completed nothing for %d cycles" % (
            self.cycle, i, self.m.cores[i].pc, self.idle[i])]
        for n, h in enumerate(b.cores):
            mc = self.m.cores[n]
            text.append("  cpu%d state=%s pc=%d ns=%d op=%s idle=%d stall=%d tpend=%d %s" % (
                n, cover.CORE_STATES[self.read(h.state, "state")], self.read(h.pc, "pc"),
                self.read(h.ns, "ns"), model.OPS.get(self.read(h.op, "op"), "?"), self.idle[n],
                self.read(h.stall, "stall"), self.read(h.tpend, "tpend"),
                "asleep" if mc.waiting() else "stopped" if mc.stopped else ""))
        text.append("  collector state=%s full=%d  " % (
            cover.GC_STATES[self.read(b.gc.state, "gc.state")], self.read(b.gc.full, "full"))
            + " ".join("%s=%d" % (name, self.read(getattr(dut, name), name)) for name in
                       ("cst", "hold", "parked", "gc_start", "gc_waiting", "c_rq", "elig",
                        "alloc_busy", "lock_any", "g_first", "alloc_full", "alloc_low",
                        "gc_want", "gc_slow", "gc_idle")))
        self.dut._log.warning("\n".join(text))

    # ---- the run ----
    async def go(self):
        dut, b, m = self.dut, self.b, self.m
        everyone = set(range(self.ncpu))
        stopping = 0
        asleep = 0
        end = "budget"
        while True:
            # Out of time: stop at the next cycle the collector is idle, so
            # that the last comparison does not find it half way through
            # the registers.
            # Nor while a processor is in the middle of a long wait: that has
            # to end, or the watchdog has to see that it does not.
            if (self.cycle >= self.maxcyc and max(self.idle) < 1000 and
                    (not self.gc_busy or self.cycle >= self.maxcyc + 20000)):
                break
            await FallingEdge(dut.clk)
            self.cycle += 1
            if self.dirty:
                if self.deep_due and not self.gc_busy:
                    # One processor, just past an instruction, collector idle:
                    # nothing is half written.
                    self.deep()
                    self.deep_due = False
                else:
                    self.compare(self.dirty)
                self.dirty = set()
            elif self.cycle % 97 == 0 and not self.gc_busy:
                # Now and then with no event to prompt it, in case something
                # changed that nothing announced. Not while the collector is
                # at work: it redirects the registers one at a time, and
                # until it has done them all, two that hold the same cell
                # can hold different addresses.
                self.compare(everyone)

            out_valid = self.read(dut.out_valid, "out_valid")
            states, stalls, found = [], [], []
            for i, h in enumerate(b.cores):
                state = self.read(h.state, "state")
                stall = self.read(h.stall, "stall")
                states.append(state)
                stalls.append(stall)
                mc = m.cores[i]
                if mc.started and not mc.stopped and not mc.waiting():
                    self.idle[i] += 1        # it should be getting somewhere
                else:
                    self.idle[i] = 0
                kind = None
                if not stall:
                    kenter = self.read(h.kenter, "kenter")
                    fin = self.read(h.fin, "fin")
                    if kenter and fin:
                        self.fail("cpu%d: completes an instruction and enters the kernel at once" % i)
                    if kenter:
                        kind = "kenter"
                    elif fin:
                        kind = "retire"
                    elif state not in (S_HALT, S_TRAP):
                        nstate = self.read(h.nstate, "nstate")
                        if nstate == S_HALT:
                            kind = "halt"
                        elif nstate == S_TRAP:
                            kind = "trap"
                if kind:
                    found.append((i, kind, h))
                elif (out_valid >> i) & 1:
                    self.fail("cpu%d: console output with no instruction completing" % i)
            # What the collector is doing in this cycle, which is the one
            # the instructions found above complete in.
            gstate = self.read(b.gc.state, "gc.state")
            self.gc_busy = gstate != G_IDLE
            if self.gc_busy:
                self.gc_full = self.read(b.gc.full, "gc.full")
            for i, kind, h in found:
                self.event(i, kind, h, out_valid)
            if m.pending:
                self.cover_shared()
                self.dirty |= everyone
            if found:
                m.end_cycle()
            self.sample(states, stalls, gstate)

            # how it ends
            stopped = [c for c in m.cores if c.stopped]
            if stopped:
                if not stopping and any(c.started and not c.stopped for c in m.cores):
                    self.cov.hit("sharing", "stopped by another's halt or fault")
                stopping += 1
                parked = self.read(dut.parked, "parked")
                if parked == (1 << self.ncpu) - 1 and not found and not self.dirty:
                    end = "halt" if any(c.halted for c in stopped) else \
                        "fault:" + model.CAUSE_NAMES[stopped[0].cause]
                    break
                if stopping > 20000:
                    self.fail("the machine has stopped but a processor is still busy")
                continue
            running = False
            for i, core in enumerate(m.cores):
                if not core.started or core.waiting():
                    continue
                running = True
                if WATCH and self.idle[i] and self.idle[i] % WATCH == 0:
                    self.snapshot(i)
                if self.idle[i] > WATCHDOG:
                    self.fail("cpu%d at %d: nothing completed in %d cycles" % (
                        i, core.pc, self.idle[i]))
            if running or found:
                asleep = 0
            else:
                asleep += 1
                if asleep > 300:
                    end = "asleep"
                    break
            if found and self.ncpu == 1 and self.events % 150 == 0:
                self.deep_due = True

        # the end: one more look at everything
        await FallingEdge(dut.clk)
        self.cycle += 1
        if self.dirty or not self.gc_busy:
            self.compare(everyone)
        if self.read(dut.halted, "halted") != int(any(c.halted for c in m.cores)):
            self.fail("the halted output is wrong")
        trapped = [c for c in m.cores if c.trapped]
        if self.read(dut.trapped, "trapped") != int(bool(trapped)):
            self.fail("the trapped output is wrong")
        if trapped and self.read(dut.cause, "cause") != trapped[0].cause:
            self.fail("the cause output is %d, the model says %d" % (
                self.read(dut.cause, "cause"), trapped[0].cause))
        if end != "budget" and self.read(b.gc.state, "gc.state") == G_IDLE:
            self.deep()
        for i, core in enumerate(m.cores):
            if core.started and not core.stopped and not core.waiting():
                self.longest_gap = max(self.longest_gap, self.idle[i])
        self.finish_cover()
        return end

    def finish_cover(self):
        cov, dut = self.cov, self.dut
        if not self.b.caches:
            return
        for lvl in ("l1", "l2", "l3"):
            acc = self.read(getattr(dut, lvl + "_acc"), lvl)
            miss = self.read(getattr(dut, lvl + "_miss"), lvl)
            if miss:
                cov.hit("cache", "%s miss" % lvl.upper())
            if acc > miss:
                cov.hit("cache", "%s hit" % lvl.upper())
        if self.read(dut.pf_issued, "pf_issued"):
            cov.hit("cache", "prefetch issued")
        if self.read(dut.pf_used, "pf_used"):
            cov.hit("cache", "prefetch used")


def dump_failure(faildir, name, text, run, error):
    os.makedirs(faildir, exist_ok=True)
    with open(os.path.join(faildir, name + ".s"), "w") as f:
        f.write(text)
    with open(os.path.join(faildir, name + ".log"), "w") as f:
        f.write("%s\n\nlast events (cycle, processor, event):\n" % error)
        for cycle, cpu, ev in run.trace[-60:]:
            f.write("  %7d  cpu%d  %r\n" % (cycle, cpu, ev))
        f.write("\nmodel registers at the end:\n")
        for core in run.m.cores:
            f.write("  cpu%d pc=%d ns=%d epc=%d ecause=%d timer=%d tpend=%d\n" % (
                core.cpu, core.pc, core.ns, core.epc, core.ecause, core.timer, core.tpend))
            for k in range(32):
                if core.regs[k] != model.NIL_WORD:
                    f.write("    %s r%-2d %s\n" % ("normal" if k >= 16 else "secure", k & 15,
                                                show(core.regs[k])))


@cocotb.test()
async def random_programs(dut):
    params = json.loads(os.environ["C64_PARAMS"])
    seed0 = int(os.environ.get("C64_SEED", "1"))
    count = int(os.environ.get("C64_COUNT", "1"))
    maxcyc = int(os.environ.get("C64_MAXCYC", "30000"))
    out = os.environ.get("C64_OUT")
    faildir = os.environ.get("C64_FAILDIR", os.path.join(HERE, "failures"))
    tag = os.environ.get("C64_TAG", "run")
    asm_file = os.environ.get("C64_ASM")

    cocotb.start_soon(Clock(dut.clk, 10, unit="ns").start())
    bench = Bench(dut, params)
    results, failures = [], []
    for seed in range(seed0, seed0 + count):
        if asm_file:
            with open(asm_file) as f:
                text = f.read()
        else:
            text = gen.generate(seed, params["AW"], params["NCPU"], params.get("GEN"))
        image = await bench.load(asm.assemble(text))
        run = Run(bench, image, maxcyc)
        try:
            end = await run.go()
        except Mismatch as error:
            end = "MISMATCH"
            failures.append("seed %d: %s" % (seed, error))
            dut._log.error("seed %d: %s", seed, error)
            dump_failure(faildir, "%s_seed%d" % (tag, seed), text, run, error)
        results.append({"seed": seed, "end": end, "cycles": run.cycle, "events": run.events,
                        "gap": run.longest_gap, "deep": run.deep_checks})
    if out:
        bench.cov.save(out, params=params, results=results, failures=failures)
    assert not failures, "%d of %d programs did not match the model:\n%s" % (
        len(failures), count, "\n".join(failures))
