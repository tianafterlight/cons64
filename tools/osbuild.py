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
          "kernel_vector:",
          "    mov sp, r0               ; a fresh kernel stack",
          "    mfs r1, cause",
          "    call k_f_kernel_entry",
          "kernel_exit:                 ; leave nothing behind in the registers",
          ] + ["    mov r%d, r0" % i for i in range(1, 15)] + [
          "    eret",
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
