#!/usr/bin/env python3
"""Does the testbench notice a broken design?

Each entry below changes one thing in a copy of the hardware. The testbench
is then run on the copy: a few programs first, more if those all match. A
testbench worth having reports a mismatch for every change that alters what
a program can observe.

    verif/mutants.py                 all of them
    verif/mutants.py blt-unsigned    some of them
    verif/mutants.py --list
    verif/mutants.py --coverage      the ones only coverage can notice

The last entry is expected to go unnoticed, and says why: in the random
programs two processors do not exchange with the same cell at the same
time, so the lock that only matters then is left to the hand-written
tests in tests/.

Some changes alter nothing a program can observe: the answers stay right
and something the hardware is meant to do stops happening. No comparison
with a model can see those. --coverage runs the whole regression on each of
them and expects it to fail the other way, with coverage bins that the
baseline has and the copy never reaches.
"""
import argparse
import os
import shutil
import subprocess
import sys
import tempfile
import time

HERE = os.path.dirname(os.path.abspath(__file__))
ROOT = os.path.dirname(HERE)

CORE, GC, TOP, CACHE = "cons64_core.v", "cons64_gc.v", "cons64_top.v", "cons64_cache.v"
STRIDE = "cons64_stride.v"

# name, file, text to find (once), replacement, what it breaks
MUTANTS = [
    ("add-half-checked", CORE,
     "if (both_fix) begin\n                    rd_we = 1'b1; rd_wdata = {`TAG_FIXNUM, pa + pb}",
     "if (ta == `TAG_FIXNUM) begin\n                    rd_we = 1'b1; rd_wdata = {`TAG_FIXNUM, pa + pb}",
     "ADD checks the tag of one operand only"),
    ("sub-reversed", CORE, "pa - pb", "pb - pa", "SUB subtracts the wrong way round"),
    ("mul-59-bits", CORE, "wire [59:0] prod = pa * pb;",
     "wire [59:0] prod = (pa * pb) & 60'h7FFFFFFFFFFFFFF;", "MUL loses the top bit"),
    ("addi-unsigned", CORE, "pa + {{46{imm14[13]}}, imm14}", "pa + {46'd0, imm14}",
     "ADDI does not sign-extend"),
    ("li-unsigned", CORE, "{`TAG_FIXNUM, {42{imm18[17]}}, imm18}", "{`TAG_FIXNUM, 42'd0, imm18}",
     "LI does not sign-extend"),
    ("lsym-signed", CORE, "{`TAG_SYMBOL, 42'd0, imm18}", "{`TAG_SYMBOL, {42{imm18[17]}}, imm18}",
     "LSYM sign-extends"),
    ("car-nil-faults", CORE, "if (ta == `TAG_NIL) begin", "if (1'b0) begin",
     "CAR and CDR of NIL fault instead of giving NIL"),
    ("cdr-reads-car", CORE, "mem_addr = (op == `OP_CDR) ? (pa[AW-1:0] | A_ONE) : pa[AW-1:0];",
     "mem_addr = pa[AW-1:0];", "CDR reads the car"),
    ("setcdr-writes-car", CORE,
     "mem_addr = (op == `OP_SETCDR) ? (pd[AW-1:0] | A_ONE) : pd[AW-1:0];",
     "mem_addr = pd[AW-1:0];", "SETCDR writes the car"),
    ("blt-unsigned", CORE, "$signed(pd) < $signed(pa)", "pd < pa", "BLT compares unsigned"),
    ("beq-ignores-tag", CORE, "if ((vd == va) == (op == `OP_BEQ))",
     "if ((pd == pa) == (op == `OP_BEQ))", "BEQ and BNE compare the payload only"),
    ("bntag-is-btag", CORE, "if ((td == ra) == (op == `OP_BTAG))", "if (td == ra)",
     "BNTAG behaves as BTAG"),
    ("jal-saves-own-address", CORE,
     "rd_wdata = {`TAG_CODE, {(60-PCW){1'b0}}, pc_plus1};", "rd_wdata = {`TAG_CODE, {(60-PCW){1'b0}}, pc};",
     "JAL saves its own address, not the next"),
    ("jr-any-tag", CORE, "if (ta == `TAG_CODE) begin", "if (1'b1) begin",
     "JR jumps through any word"),
    ("r0-writable", CORE, "end else if (rd_we && rd != 4'd0) begin", "end else if (rd_we) begin",
     "r0 can be written"),
    ("timer-counts-kernel", CORE, "if (fin && ns && timer != 32'd0) begin",
     "if (fin && timer != 32'd0) begin", "the timer counts secure-world instructions too"),
    ("svc-returns-to-itself", CORE, "kcause = `CAUSE_SVC; kepc = pc_plus1;",
     "kcause = `CAUSE_SVC; kepc = pc;", "SVC leaves its own address in epc"),
    ("interrupt-stays-pending", CORE, "if (kcause == `CAUSE_TIMER) tpend <= 1'b0;", "",
     "taking the timer interrupt does not clear it"),
    ("out-unprivileged", CORE, "(op == `OP_SETU) || (op == `OP_OUT);", "(op == `OP_SETU);",
     "the normal world may use OUT"),
    ("no-code-check", CORE, "end else if (ns == in_sec) begin", "end else if (1'b0) begin",
     "either world may run the other's code"),
    ("core-opens-secure-cells", CORE, "wire sec_ok   = !ns || ((SEC_CHECK & 1) == 0);",
     "wire sec_ok   = 1'b1;",
     "the processor's check on secure pointers is gone (the memory's still stands)"),
    ("memory-opens-secure-cells", TOP,
     "assign mem_fault[gi] = ((SEC_CHECK & 2) != 0) && world_ns[gi] &&",
     "assign mem_fault[gi] = 1'b0 && world_ns[gi] &&",
     "the memory's check on secure cells is gone (the processor's still stands)"),
    ("xchg-returns-new", CORE, "rd_we = 1'b1; rd_wdata = bar_hold; fin = 1'b1;",
     "rd_we = 1'b1; rd_wdata = vd; fin = 1'b1;", "XCHG leaves the register unchanged"),
    ("mfs-cause-wrong", CORE, "rd_wdata = {`TAG_FIXNUM, 56'd0, ecause};",
     "rd_wdata = {`TAG_FIXNUM, 56'd0, cause};", "MFS reads the wrong cause register"),
    ("getu-reads-secure", CORE, "wire        a_bank = (op == `OP_GETU) ? 1'b1 : ns;",
     "wire        a_bank = ns;", "GETU reads the kernel's own register"),
    ("setu-writes-secure", CORE, "rd_we = 1'b1; rd_user = 1'b1; rd_wdata = va; fin = 1'b1;",
     "rd_we = 1'b1; rd_user = 1'b0; rd_wdata = va; fin = 1'b1;",
     "SETU writes the kernel's own register"),
    ("eret-stays-secure", CORE, "if (do_eret) ns <= 1'b1;", "",
     "ERET jumps but does not change world"),
    ("seclimit-any-tag", CORE, "if (rd == `SP_KSTATE || rd == `SP_KICK ||",
     "if (rd == `SP_KSTATE || rd == `SP_KICK || rd == `SP_SECLIMIT ||",
     "SECLIMIT accepts a word that is not a number"),
    ("no-read-barrier", CORE, "if (load_old) begin", "if (1'b0) begin",
     "pointers into the old half are loaded as they are"),
    ("reserve-ignored", CORE, "wire full_now = alloc_full || (ns && alloc_low);",
     "wire full_now = alloc_full;", "the normal world may use the kernel's reserve"),
    ("reserve-for-everyone", CORE, "wire full_now = alloc_full || (ns && alloc_low);",
     "wire full_now = alloc_full || alloc_low;", "the reserve is kept from the kernel too"),
    ("reserve-off-by-one", GC, ">= {1'b0, atop_off};", "> {1'b0, atop_off};",
     "the reserve is one word short"),
    ("ulive-in-words", GC, "ulive  <= {1'b0, free_off[AW-1:1]};", "ulive  <= free_off;",
     "ULIVE counts words, not cells"),
    ("moved-cells-lose-mark", GC, "assign mem_sec    = (cur[63:60] == `TAG_SCONS);",
     "assign mem_sec    = 1'b0;", "a secure cell the collector moves is no longer marked secure"),
    ("cache-forgets-write", CACHE, "dirty[u_e] <= 1'b1;", "dirty[u_e] <= 1'b0;",
     "a written cache line is not marked for writing back"),
    ("kick-interrupts-self", CORE, "`SP_KICK:     if (j != CPU) tpend <= 1'b1;",
     "`SP_KICK:     tpend <= 1'b1;", "KICK interrupts the processor that executes it too"),
    ("wait-does-not-wait", CORE, "if (tpend) begin woke = 1'b1; fin = 1'b1; end",
     "begin woke = 1'b1; fin = 1'b1; end", "WAIT goes on at once"),
    ("boot-restarts", CORE, "`SP_BOOT:     if (state == S_PARK) begin",
     "`SP_BOOT:     if (1'b1) begin", "BOOT restarts processors that are running"),
    ("collection-does-not-wait", TOP, "wire            all_parked = &(parked | asker_1h);",
     "wire            all_parked = 1'b1;",
     "a collection starts while other processors are in the middle of an instruction"),
    ("ulive-of-cpu0", GC, "root_c     <= start_cpu;", "root_c     <= {CW{1'b0}};",
     "the first registers collected are processor 0's, whoever asked"),
    ("two-cells-at-once", TOP, "!(c_alloc[gi] && alloc_busy && (alloc_owner != ME));", "1'b1;",
     "two processors may be creating a cell at the same time"),
    ("requests-not-in-turn", TOP,
     "if (gc_start[q] && (q[CW-1:0] > gc_last)) req_next = q[CW-1:0];",
     "if (gc_start[q] && 1'b0) req_next = q[CW-1:0];",
     "of two processors asking for a collection, the lower-numbered always wins"),
    # Expected to go unnoticed here; see the top of this file.
    ("xchg-without-lock", TOP, "!(lock_any && !c_lock[gi]) &&", "1'b1 &&",
     "another processor is served between the read and the write of an XCHG"),
]
EXPECTED_UNNOTICED = {
    "xchg-without-lock": "needs two processors exchanging with one cell; the tests of XCHG in tests/",
}

# Every program still gets the right answer on these. Same fields as above.
COVERAGE_ONLY = [
    ("predictor-never-fires", STRIDE,
     "wire fire = obs && match && moved && same && (nconf >= 2'd2) &&",
     "wire fire = 1'b0 && obs && match && moved && same && (nconf >= 2'd2) &&",
     "the stride predictor never asks for a line ahead of the program"),
    MUTANTS[-1],
]


def change(rtl, fname, old, new):
    """A fresh copy of the hardware in `rtl` with one text replaced. Returns
    how many times the text was found; the copy is changed only if once."""
    shutil.rmtree(rtl, ignore_errors=True)
    shutil.copytree(os.path.join(ROOT, "rtl"), rtl)
    path = os.path.join(rtl, fname)
    with open(path) as f:
        text = f.read()
    if text.count(old) == 1:
        with open(path, "w") as f:
            f.write(text.replace(old, new))
    return text.count(old)


def coverage_only(base, jobs):
    """The whole regression on each entry of COVERAGE_ONLY. Returns how many
    did not go as expected."""
    unexpected = 0
    for name, fname, old, new, what in COVERAGE_ONLY:
        rtl, build = os.path.join(base, "rtl"), os.path.join(base, "build")
        found = change(rtl, fname, old, new)
        if found != 1:
            print("%-28s the text to change is in %s %d times; skipped" % (name, fname, found))
            unexpected += 1
            continue
        started = time.time()
        out = subprocess.run(
            [sys.executable, os.path.join(HERE, "run.py"), "--rtl", rtl, "--build-dir", build,
             "--jobs", str(jobs), "--failures", os.path.join(build, "failures"),
             "--report", os.path.join(build, "coverage.txt")],
            stdout=subprocess.PIPE, stderr=subprocess.STDOUT, text=True).stdout
        took = time.time() - started
        lost = [line.split("lost:", 1)[1].split("  (")[0].strip()
                for line in out.splitlines() if line.strip().startswith("lost:")]
        groups = {}
        for text in lost:
            groups[text.split(" / ")[0]] = groups.get(text.split(" / ")[0], 0) + 1
        if "build failed" in out or "FAILURES" in out or not lost:
            unexpected += 1
            print("%-28s NOT AS EXPECTED %3.0f s  %s" % (name, took, out.strip().splitlines()[-1]))
        else:
            print("%-28s no mismatch, %d bins lost  %3.0f s  %s" % (
                name, len(lost), took,
                ", ".join("%d in '%s'" % (n, g) for g, n in sorted(groups.items()))))
    return unexpected


def run_once(python, rtl, build, seeds, jobs):
    result = subprocess.run(
        [python, os.path.join(HERE, "run.py"), "--rtl", rtl, "--build-dir", build,
         "--seeds", str(seeds), "--jobs", str(jobs), "--failures", os.path.join(build, "failures"),
         "--report", os.path.join(build, "coverage.txt")],
        stdout=subprocess.PIPE, stderr=subprocess.STDOUT, text=True)
    out = result.stdout
    if "build failed" in out:
        return "does not build", out.strip().splitlines()[-1]
    if "FAILURES" in out:
        first = out.split("FAILURES", 1)[1].strip().splitlines()[0].strip()
        return "noticed", first
    if result.returncode != 0:
        return "error", out.strip().splitlines()[-1]
    return None, ""


def main():
    ap = argparse.ArgumentParser(description=__doc__.split("\n\n")[0])
    ap.add_argument("names", nargs="*")
    ap.add_argument("--list", action="store_true")
    ap.add_argument("--coverage", action="store_true",
                    help="the changes only coverage can notice: the whole regression on each")
    ap.add_argument("--jobs", type=int, default=os.cpu_count() or 2)
    ap.add_argument("--stages", type=int, nargs="+", default=[1, 5, 20],
                    help="seeds to try in turn, stopping at the first mismatch")
    args = ap.parse_args()
    if args.list:
        for name, _, _, _, what in MUTANTS:
            print("%-28s %s" % (name, what))
        for name, _, _, _, what in COVERAGE_ONLY[:-1]:
            print("%-28s %s  (--coverage)" % (name, what))
        return 0
    if args.coverage:
        base = tempfile.mkdtemp(prefix="cons64_mutants_")
        unexpected = coverage_only(base, args.jobs)
        shutil.rmtree(base, ignore_errors=True)
        print("\n%d of %d lowered coverage without a mismatch" % (
            len(COVERAGE_ONLY) - unexpected, len(COVERAGE_ONLY)))
        return 1 if unexpected else 0
    chosen = [m for m in MUTANTS if not args.names or m[0] in args.names]
    unknown = set(args.names) - {m[0] for m in MUTANTS}
    if unknown:
        sys.exit("no such entry: %s" % ", ".join(sorted(unknown)))

    base = tempfile.mkdtemp(prefix="cons64_mutants_")
    rows = [("(unchanged hardware)", None, None, None, "the control: must not be noticed")]
    noticed = unexpected = 0
    for name, fname, old, new, what in rows + chosen:
        rtl = os.path.join(base, "rtl")
        shutil.rmtree(rtl, ignore_errors=True)
        shutil.copytree(os.path.join(ROOT, "rtl"), rtl)
        if fname:
            path = os.path.join(rtl, fname)
            with open(path) as f:
                text = f.read()
            if text.count(old) != 1:
                print("%-28s the text to change is in %s %d times; skipped" % (
                    name, fname, text.count(old)))
                unexpected += 1
                continue
            with open(path, "w") as f:
                f.write(text.replace(old, new))
        started = time.time()
        verdict, detail = None, ""
        for seeds in args.stages:
            verdict, detail = run_once(sys.executable, rtl, os.path.join(base, "build"),
                                       seeds, args.jobs)
            if verdict:
                break
        took = time.time() - started
        control = fname is None
        if verdict == "noticed":
            noticed += 0 if control else 1
            if control or name in EXPECTED_UNNOTICED:
                unexpected += 1
            print("%-28s NOTICED     %3.0f s  %s" % (name, took, detail[:150]))
        elif verdict is None:
            why = "" if control else EXPECTED_UNNOTICED.get(name, "")
            if not control and not why:
                unexpected += 1
            print("%-28s not noticed %3.0f s  %s" % (name, took, why or what))
        else:
            unexpected += 1
            print("%-28s %s: %s" % (name, verdict, detail[:150]))
    shutil.rmtree(base, ignore_errors=True)
    print("\n%d of %d noticed; %d expected to go unnoticed; %d not as expected" % (
        noticed, len(chosen), len([m for m in chosen if m[0] in EXPECTED_UNNOTICED]), unexpected))
    return 1 if unexpected else 0


if __name__ == "__main__":
    sys.exit(main())
