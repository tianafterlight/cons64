#!/usr/bin/env python3
"""osbuild: link the kernel and some programs into one cons64 image.

Usage: osbuild.py system.os image.s

A .os file is a few settings followed by programs:

    ; quantum: 200          instructions a program runs before the timer
    ;                       hands the processor to the next one (default 200)
    ; reserve: 256          heap words kept back for the kernel (default 256)
    ;;; program             a Lisp program; os/user.lisp is put in front
    (write (+ 1 2))
    ;;; program asm         an assembly program; it starts at `main`
    main:
        svc

The image is laid out like this, and the kernel's first act is to tell the
hardware where the line is:

    0  jmp to start-up          secure world
    1  jmp to the entry code    (the normal world can only come in here)
       assembly support, then os/kernel.lisp compiled with --kernel

The same image runs on hardware with one processor or several: the kernel
asks the hardware how many there are.
    ---------------------------------------------------------------
       program 1, program 2, ...                      normal world
"""
import os
import re
import sys

ROOT = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
sys.path.insert(0, os.path.join(ROOT, "tools"))
import lispc  # noqa: E402

IDENT = re.compile(r"[A-Za-z_][\w.]*")


def prefixed(asm_text, prefix, extra=()):
    """Rename every label a unit defines, and those in `extra`, so that
    units compiled separately can sit in one image."""
    names = set(re.findall(r"^\s*([A-Za-z_][\w.]*):", asm_text, re.M)) | set(extra)
    out = []
    for line in asm_text.splitlines():
        code, sep, comment = line.partition(";")
        code = IDENT.sub(lambda m: prefix + m.group(0) if m.group(0) in names
                         else m.group(0), code)
        out.append(code + sep + comment)
    return "\n".join(out) + "\n"


# Taking and giving up the kernel's lock; see kernel_lock in support().
LOCK_WAIT = 16    # instructions between two looks at a lock that is taken
LOCK = ["    mfs r1, kstate", "    cdr r1, r1", "    cdr r1, r1", "    cdr r1, r1",
        "    li r3, 0",
        "kernel_lock_spin:",
        "    car r2, r1               ; look before trying: reading is cheaper",
        "    btag r2, nil, kernel_lock_try",
        "kernel_lock_held:            ; taken: keep off the memory for a while,",
        "    li r2, %d                ; which the processor inside needs" % LOCK_WAIT,
        "kernel_lock_pause:",
        "    addi r2, r2, -1",
        "    bne r2, r3, kernel_lock_pause",
        "    jmp kernel_lock_spin",
        "kernel_lock_try:",
        "    li r2, 1",
        "    xchg r2, r1",
        "    bntag r2, nil, kernel_lock_held"]
UNLOCK = ["    mfs r1, kstate", "    cdr r1, r1", "    cdr r1, r1", "    cdr r1, r1",
          "    setcar r1, r0"]
# r1 = this processor's place in the list of running processes: the first
# place of the kernel's state holds one cell for each processor.
PLACE = ["    mfs r1, kstate", "    car r1, r1", "    mfs r2, cpu", "    li r3, 0",
         "    beq r2, r3, kernel_place_done",
         "kernel_place_next:",
         "    cdr r1, r1", "    addi r2, r2, -1",
         "    bne r2, r3, kernel_place_next",
         "kernel_place_done:"]
IDLE_WAIT = 40    # instructions a processor with nothing to do stays out of the kernel


def support(nprograms, quantum, reserve):
    """The part of the kernel that has to be assembly."""
    a = []
    a += ["    jmp kernel_boot          ; 0: reset",
          "    jmp kernel_vector        ; 1: every entry from the normal world",
          "kernel_boot:",
          "    li r1, user_base",
          "    mts seclimit, r1         ; code below user_base is the kernel's",
          "    li r1, %d" % reserve,
          "    mts reserve, r1          ; heap words programs cannot use up",
          "    jmp k_main",
          "kernel_start:                ; where every other processor begins",
          "    call kernel_lock",
          "    mov sp, r0",
          "    call k_f_dispatch",
          "    jmp kernel_exit",
          "kernel_vector:",
          "    call kernel_lock",
          "    mov sp, r0               ; a fresh kernel stack",
          "    mfs r1, cause",
          "    call k_f_kernel_entry",
          "kernel_exit:                 ; let the next processor in,",
          ] + UNLOCK + [
          "                             ; and leave nothing behind in the registers",
          ] + ["    mov r%d, r0" % i for i in range(1, 15)] + [
          "    eret",
          "",
          "; One processor in the kernel at a time. The lock is the fourth place",
          "; of the kernel's state: NIL when free. XCHG puts a 1 there and gets",
          "; back what was there, and only one processor can get back NIL.",
          "kernel_lock:",
          ] + LOCK + [
          "    ret",
          "",
          "k_f_idle:                    ; step out of the kernel for a moment",
          ] + UNLOCK + [
          "    li r1, 0",
          "    li r2, %d" % IDLE_WAIT,
          "k_idle_wait:",
          "    addi r2, r2, -1",
          "    bne r2, r1, k_idle_wait",
          ] + [line.replace("kernel_lock_", "k_idle_") for line in LOCK] + [
          "    ret",
          "",
          "k_f_sleep:                   ; step out until another processor calls",
          ] + UNLOCK + [
          "    mts wait, r0",
          ] + [line.replace("kernel_lock_", "k_sleep_") for line in LOCK] + [
          "    ret",
          "",
          "k_f_current:                 ; -> the process this processor is running",
          ] + [line.replace("kernel_place_", "k_cur_") for line in PLACE] + [
          "    car r1, r1",
          "    ret",
          "",
          "k_f_set_current:",
          "    mov r4, r1",
          ] + [line.replace("kernel_place_", "k_setcur_") for line in PLACE] + [
          "    setcar r1, r4",
          "    ret",
          "",
          "k_f_cpu:", "    mfs r1, cpu", "    ret", "",
          "k_f_ncpu:", "    mfs r1, ncpu", "    ret", "",
          "k_f_kick:", "    mts kick, r0", "    ret", "",
          "k_f_start_cpus:",
          "    lcode r1, kernel_start",
          "    mts boot, r1",
          "    ret",
          "",
          "k_f_save_context:            ; -> (r1 .. r15 resume-address) of the program",
          "    mfs r1, epc",
          "    scons r1, r1, r0"]
    for i in range(15, 0, -1):
        a += ["    getu r2, r%d" % i, "    scons r1, r2, r1"]
    a += ["    ret", "", "k_f_restore_context:         ; r1 = a saved context"]
    for i in range(1, 16):
        a += ["    car r2, r1", "    cdr r1, r1", "    setu r%d, r2" % i]
    a += ["    car r2, r1", "    mts epc, r2", "    ret", "",
          "k_f_clear_user_regs:"]
    a += ["    setu r%d, r0" % i for i in range(1, 16)]
    a += ["    ret", "", "k_f_program_table:           ; -> start addresses, first to last",
          "    mov r1, r0"]
    for i in range(nprograms, 0, -1):
        a += ["    lcode r2, u%d_main" % i, "    scons r1, r2, r1"]
    a += ["    ret", "", "k_f_quantum:", "    li r1, %d" % quantum, "    ret", "",
          "k_f_collect:", "    gc", "    ret", "",
          "k_f_user_live:", "    mfs r1, ulive", "    ret", ""]
    return "\n".join(a) + "\n"


def parse(text):
    """Returns (settings, [(kind, source text)])."""
    settings = {"quantum": 200, "reserve": 256}
    programs = []
    for line in text.splitlines():
        m = re.match(r"\s*;;;\s*program\s*(asm)?\s*$", line)
        if m:
            programs.append(["asm" if m.group(1) else "lisp", []])
        elif programs:
            programs[-1][1].append(line)
        else:
            m = re.match(r"\s*;+\s*(quantum|reserve):\s*(\d+)", line)
            if m:
                settings[m.group(1)] = int(m.group(2))
    return settings, [(k, "\n".join(src) + "\n") for k, src in programs]


def build_text(text, source="<input>"):
    """Returns (assembly text of the whole image, {symbol name: id})."""
    settings, programs = parse(text)
    if not programs:
        raise lispc.CompileError("no ';;; program' section")
    for key in ("quantum", "reserve"):
        if not 0 <= settings[key] <= 131071:     # must fit one li instruction
            raise lispc.CompileError("%s must be between 0 and 131071" % key)
    symbols = {"t": 1}
    with open(os.path.join(ROOT, "os", "kernel.lisp")) as f:
        comp = lispc.Compiler("kernel", symbols)
        try:
            kernel = comp.compile(f.read(), "os/kernel.lisp")
        except lispc.CompileError as e:
            raise lispc.CompileError("os/kernel.lisp: %s" % e)
    with open(os.path.join(ROOT, "os", "user.lisp")) as f:
        prelude = f.read()
    parts = ["; cons64 system image built by osbuild from %s\n" % source,
             support(len(programs), settings["quantum"], settings["reserve"]),
             prefixed(kernel, "k_", comp.externs),
             "user_base:                   ; ---- the normal world starts here ----\n"]
    for n, (kind, src) in enumerate(programs, 1):
        if kind == "lisp":
            try:
                src = lispc.Compiler("user", symbols).compile(
                    prelude + src, "%s, program %d" % (source, n))
            except lispc.CompileError as e:
                raise lispc.CompileError("program %d: %s" % (n, e))
        parts.append(prefixed(src, "u%d_" % n))
    return "\n".join(parts), symbols


def main():
    if len(sys.argv) != 3:
        sys.exit(__doc__)
    try:
        with open(sys.argv[1]) as f:
            text, _ = build_text(f.read(), sys.argv[1])
    except lispc.CompileError as e:
        sys.exit("%s: %s" % (sys.argv[1], e))
    with open(sys.argv[2], "w") as f:
        f.write(text)


if __name__ == "__main__":
    main()
