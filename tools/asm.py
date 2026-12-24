#!/usr/bin/env python3
"""cons64 assembler: assembly text in, one 32-bit hex word per line out.

Usage: asm.py program.s program.hex
"""
import re
import sys

TAGS = {"fixnum": 0, "cons": 1, "nil": 2, "symbol": 3, "sym": 3, "code": 4,
        "scons": 5}
# Special registers, read with mfs and written with mts (secure world only).
SPECIALS = {"epc": 0, "cause": 1, "kstate": 2, "timer": 3, "seclimit": 4,
            "reserve": 5, "ulive": 6, "cpu": 7, "ncpu": 8, "boot": 9, "kick": 10,
            "wait": 11}
REG_ALIASES = {"zero": 0, "nil": 0, "lr": 14, "sp": 15}

# mnemonic -> (opcode, operand format)
OPS = {
    "halt":   (0x01, ""),
    "li":     (0x02, "rd,imm18"),
    "lsym":   (0x03, "rd,imm18"),
    "mov":    (0x04, "rd,ra"),
    "add":    (0x05, "rd,ra,rb"),
    "sub":    (0x06, "rd,ra,rb"),
    "mul":    (0x07, "rd,ra,rb"),
    "addi":   (0x08, "rd,ra,imm14"),
    "cons":   (0x09, "rd,ra,rb"),
    "car":    (0x0A, "rd,ra"),
    "cdr":    (0x0B, "rd,ra"),
    "setcar": (0x0C, "rd,ra"),
    "setcdr": (0x0D, "rd,ra"),
    "jmp":    (0x0E, "addr18"),
    "jal":    (0x0F, "rd,addr18"),
    "jr":     (0x10, "ra"),
    "beq":    (0x11, "rd,ra,addr14"),
    "bne":    (0x12, "rd,ra,addr14"),
    "blt":    (0x13, "rd,ra,addr14"),
    "btag":   (0x14, "rd,tag,addr14"),
    "bntag":  (0x15, "rd,tag,addr14"),
    "gc":     (0x16, ""),
    "lcode":  (0x17, "rd,addr18"),
    # Secure world only, except svc, which is how the normal world enters it.
    "scons":  (0x18, "rd,ra,rb"),
    "svc":    (0x19, ""),
    "eret":   (0x1A, ""),
    "mfs":    (0x1B, "rd,spec_a"),
    "mts":    (0x1C, "spec_d,ra"),
    "getu":   (0x1D, "rd,ra"),       # rd = normal-world register ra
    "setu":   (0x1E, "rd,ra"),       # normal-world register rd = ra
    "out":    (0x1F, "ra"),
    # Either world: exchange rd with the car of the cell ra points to, as one
    # step no other processor can come between.
    "xchg":   (0x20, "rd,ra"),
}

# The stack is an ordinary list held in sp, so push and pop are just list
# operations and the collector manages stack memory like everything else.
PSEUDO = {
    "push": lambda a: [("cons", ["sp", a[0], "sp"])],
    "spush": lambda a: [("scons", ["sp", a[0], "sp"])],   # the kernel's stack
    "pop":  lambda a: [("car", [a[0], "sp"]), ("cdr", ["sp", "sp"])],
    "call": lambda a: [("jal", ["lr", a[0]])],
    "ret":  lambda a: [("jr", ["lr"])],
    "nop":  lambda a: [("mov", ["r0", "r0"])],
}


class AsmError(Exception):
    pass


def parse_reg(tok):
    t = tok.lower()
    if t in REG_ALIASES:
        return REG_ALIASES[t]
    m = re.fullmatch(r"r(\d+)", t)
    if not m or not 0 <= int(m.group(1)) <= 15:
        raise AsmError("bad register '%s'" % tok)
    return int(m.group(1))


def parse_int(tok, labels):
    if tok in labels:
        return labels[tok]
    try:
        return int(tok, 0)
    except ValueError:
        raise AsmError("bad number or unknown label '%s'" % tok)


def signed_field(value, bits):
    lo, hi = -(1 << (bits - 1)), (1 << (bits - 1)) - 1
    if not lo <= value <= hi:
        raise AsmError("%d does not fit in %d signed bits" % (value, bits))
    return value & ((1 << bits) - 1)


def addr_field(value):
    if not 0 <= value < (1 << 14):
        raise AsmError("code address %d out of range" % value)
    return value


def assemble(text):
    items = []      # (lineno, mnemonic, operands) after pseudo expansion
    labels = {}
    for lineno, raw in enumerate(text.splitlines(), 1):
        line = raw.split(";", 1)[0].strip()
        while True:
            m = re.match(r"([A-Za-z_][\w.]*):\s*", line)
            if not m:
                break
            if m.group(1) in labels:
                raise AsmError("line %d: duplicate label '%s'" % (lineno, m.group(1)))
            labels[m.group(1)] = len(items)
            line = line[m.end():]
        if not line:
            continue
        parts = line.split(None, 1)
        mnem = parts[0].lower()
        args = [a.strip() for a in parts[1].split(",")] if len(parts) > 1 else []
        if mnem in PSEUDO:
            for m2, a2 in PSEUDO[mnem](args):
                items.append((lineno, m2, a2))
        else:
            items.append((lineno, mnem, args))

    words = []
    for lineno, mnem, args in items:
        try:
            if mnem == ".word":
                words.append(parse_int(args[0], labels) & 0xFFFFFFFF)
                continue
            if mnem not in OPS:
                raise AsmError("unknown instruction '%s'" % mnem)
            opcode, fmt = OPS[mnem]
            fields = fmt.split(",") if fmt else []
            if len(args) != len(fields):
                raise AsmError("%s expects %d operand(s), got %d"
                               % (mnem, len(fields), len(args)))
            word = opcode << 26
            for field, arg in zip(fields, args):
                if field == "rd":
                    word |= parse_reg(arg) << 22
                elif field == "ra":
                    word |= parse_reg(arg) << 18
                elif field == "rb":
                    word |= parse_reg(arg) << 14
                elif field in ("spec_a", "spec_d"):
                    if arg.lower() not in SPECIALS:
                        raise AsmError("unknown special register '%s'" % arg)
                    word |= SPECIALS[arg.lower()] << (18 if field == "spec_a" else 22)
                elif field == "tag":
                    # A tag by name, or any 4-bit number: a branch on a tag
                    # no word has is still an instruction.
                    if arg.lower() in TAGS:
                        word |= TAGS[arg.lower()] << 18
                    elif arg.isdigit() and int(arg) < 16:
                        word |= int(arg) << 18
                    else:
                        raise AsmError("unknown tag '%s'" % arg)
                elif field == "imm18":
                    word |= signed_field(parse_int(arg, labels), 18)
                elif field == "imm14":
                    word |= signed_field(parse_int(arg, labels), 14)
                elif field in ("addr18", "addr14"):
                    word |= addr_field(parse_int(arg, labels))
            words.append(word)
        except AsmError as e:
            raise AsmError("line %d: %s" % (lineno, e))
    return words


def main():
    if len(sys.argv) != 3:
        sys.exit(__doc__)
    try:
        with open(sys.argv[1]) as f:
            words = assemble(f.read())
    except AsmError as e:
        sys.exit("%s: %s" % (sys.argv[1], e))
    with open(sys.argv[2], "w") as f:
        for w in words:
            f.write("%08x\n" % w)


if __name__ == "__main__":
    main()
