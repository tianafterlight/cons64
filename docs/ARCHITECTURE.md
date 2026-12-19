# cons64 architecture

## Words

Every register and every memory word is 64 bits: a 4-bit tag in bits 63:60 and
a 60-bit payload in bits 59:0.

| Tag | Name | Payload |
|---|---|---|
| 0 | FIXNUM | 60-bit signed integer |
| 1 | CONS | heap address of a two-word cell (car, then cdr) |
| 2 | NIL | zero |
| 3 | SYMBOL | symbol id |
| 4 | CODE | code address |
| 15 | FWD | used only by the collector, never visible to programs |

## Registers

Sixteen registers, `r0` to `r15`. `r0` always reads NIL and ignores writes. All
registers are NIL after reset. By assembler convention `r14` is `lr` (return
address) and `r15` is `sp` (the stack, held as a list).

The registers are the garbage collector's only roots. Because they are tagged,
the collector knows exactly which ones hold pointers.

## Instructions

Instructions are 32 bits. Code lives in a separate ROM of up to 16384 words.

| Bits | Field |
|---|---|
| 31:26 | opcode |
| 25:22 | rd |
| 21:18 | ra (or a tag literal) |
| 17:14 | rb |
| 17:0 | imm18, when ra and rb are not both used |
| 13:0 | imm14 |

| Opcode | Instruction | Effect |
|---|---|---|
| 01 | `halt` | stop |
| 02 | `li rd, imm18` | rd = fixnum |
| 03 | `lsym rd, imm18` | rd = symbol |
| 04 | `mov rd, ra` | rd = ra |
| 05 | `add rd, ra, rb` | fixnum add; traps unless both are fixnums |
| 06 | `sub rd, ra, rb` | fixnum subtract |
| 07 | `mul rd, ra, rb` | fixnum multiply |
| 08 | `addi rd, ra, imm14` | fixnum add immediate |
| 09 | `cons rd, ra, rb` | allocate a cell with car = ra, cdr = rb |
| 0A | `car rd, ra` | rd = car; NIL gives NIL; other non-cons traps |
| 0B | `cdr rd, ra` | rd = cdr; same rules |
| 0C | `setcar rd, ra` | car of the cell in rd = ra |
| 0D | `setcdr rd, ra` | cdr of the cell in rd = ra |
| 0E | `jmp addr` | jump |
| 0F | `jal rd, addr` | rd = code-tagged return address, then jump |
| 10 | `jr ra` | jump to ra; traps unless ra is code-tagged |
| 11 | `beq rd, ra, addr` | branch if the two words are identical (Lisp `EQ`) |
| 12 | `bne rd, ra, addr` | branch if they differ |
| 13 | `blt rd, ra, addr` | signed fixnum compare; traps on non-fixnums |
| 14 | `btag rd, tag, addr` | branch if rd has this tag |
| 15 | `bntag rd, tag, addr` | branch if it does not |
| 16 | `gc` | force a collection |
| 17 | `lcode rd, addr` | rd = code-tagged pointer to addr |

All jump and branch targets are absolute. Opcode 00 is illegal on purpose, so
running into zeroed memory traps.

Assembler shorthands: `push r` is `cons sp, r, sp`; `pop r` is `car r, sp`
followed by `cdr sp, sp`; `call l` is `jal lr, l`; `ret` is `jr lr`.

Fixnum arithmetic wraps at 60 bits without trapping. That is a known gap.

## Traps

A trap stops the processor and records a cause.

| Cause | Meaning |
|---|---|
| 1 | type: an operand had the wrong tag |
| 2 | out of memory: the heap is still full after a collection |
| 3 | illegal instruction |
| 4 | jump: `jr` through a word that is not code-tagged |

## Why pointers cannot be forged

Only `cons` produces a CONS-tagged word, and only `jal` and `lcode` produce a
CODE-tagged word, in both cases from an address fixed in the program text.
Arithmetic refuses anything that is not a fixnum, and no instruction changes a
tag. A program therefore cannot manufacture a pointer to memory it was not
given, or jump to an address it computed.

## Core timing

The core has two stages, fetch and execute. The synchronous code ROM holds the
fetched instruction in its output register. On an instruction's final execute
cycle, the ROM fetches its sequential successor. Execution commits results at
the same clock edge that captures the successor, which can then read those
results. Operand tag checks run in the execute stage alongside the operation.

| Instruction | Execute cycles |
|---|---|
| Register operations, branches, jumps, `setcar`, `setcdr` | 1 |
| `car` or `cdr` of NIL | 1 |
| `car` or `cdr` of a cons, or `cons` without collection | 2 |

Reset and taken control transfers need one fetch cycle to fill the pipeline.
A taken branch or jump discards the sequential word that was fetched during
execution. A heap operation holds the current instruction until its last cycle.
Collection also holds the instruction, so a `cons` that retries after collection
reads the updated register roots.

## Heap and collector

The heap is 2^AW words (parameter `AW`, default 12), divided into two equal
semispaces. Allocation bumps a pointer by two words. When the active space is
full, `cons` starts a collection and retries; if the space is still full
afterwards, it traps.

The collector is a state machine in `rtl/cons64_gc.v` that shares the heap's
single memory port with the core. It implements Cheney's copying algorithm:

1. Flip: the empty space becomes the new active space.
2. Forward each of the 16 registers.
3. Scan the copied cells in order, forwarding each word, until the scan
   pointer catches up with the allocation pointer.

Forwarding a word means: if it is a CONS pointer into the old space, copy the
cell it points to (unless already copied), leave a FWD word in the old cell,
and replace the pointer with the new address.

### cdr-chasing

With `LINEARIZE=1` (the default), after copying a cell the collector
immediately forwards that cell's cdr before doing anything else. The effect is
that the whole spine of a list is copied to consecutive addresses. A chain
stops at a non-pointer, or at a cell that was already copied, so circular and
shared structure are handled.

`LINEARIZE=0` gives plain breadth-first Cheney order for comparison.

Copying one cell takes 6 cycles. The collector stops the core for the whole
collection; making it incremental is on the roadmap.

## Verification

`make test` runs every program in `tests/` through Icarus Verilog. Each program
states its expected outcome in `; expect:` comments.

The testbench also checks a heap invariant at the end of every collection:
every CONS word in a register or in the live heap must point to an even
address inside the live part of the active space, and no FWD word may remain.

The tests were checked against deliberately broken versions of the design
(a collector that ignores forwarding words, skips the scan phase, or forwards
pointers twice; a core that skips a tag check, reads the wrong slot, or
compares unsigned). Each broken version fails at least one test.

Compiled Lisp is checked a second way. `tools/lispi.py` is a reference
interpreter for the language, and `tools/fuzz.py` generates random programs
and requires the simulated processor and the interpreter to print the same
value, both with the default heap and with a 16-cell heap that forces
collections in the middle of compiled code. See [LISP.md](LISP.md).

Not yet covered: random testing at the instruction level (the fuzzer only
produces what the compiler emits), and formal proof.
