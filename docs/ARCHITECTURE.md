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

Copying one cell takes 6 cycles when its lines are in L1. The collector stops the core for the whole
collection; making it incremental is on the roadmap.

## Heap memory system

`rtl/cons64_memsys.v` holds the heap RAM. The core and the collector reach it
through one word-wide port: a read's data arrives the cycle after the request
is accepted. With `CACHE=1` (the default) three cache levels and a stride
predictor sit between that port and the RAM.

```mermaid
flowchart TD
    core[cons64_core] <--> sel[Memory port select]
    gc[cons64_gc] <--> sel
    core <-- roots --> gc
    sel <--> l1[L1 cache]
    sel -- addresses --> sp[Stride predictor]
    sp -- prefetch --> l1
    l1 <-- on a miss --> l2[L2 cache]
    l2 <-- on a miss --> l3[L3 cache]
    l3 <-- on a miss --> ram[Heap RAM]
```

### Stalling

When L1 cannot answer a request in the cycle it is asked, the memory system
raises `stall`. The top level then holds the core, the collector and the
instruction register still for that cycle, and the request stays on the port
until it is accepted. Nothing else about the core or the collector changes,
so an L1 hit costs exactly what the heap cost before there were caches, and
the cycle counts under [Core timing](#core-timing) are the L1-hit case.

`CACHE=0` replaces all of this with a RAM that answers in one cycle and never
stalls. It is the reference the cached design is tested against.

### Cache levels

All three levels are instances of `rtl/cons64_cache.v`. Each is
set-associative and write-back, and holds whole lines of `LINE_WORDS` words
(default 8, which is four cons cells).

| Level | Default size | A miss in the level above that this level can answer costs |
|---|---|---|
| L1 | 4 sets of 2 lines, 64 words | hits add nothing |
| L2 | 16 sets of 2 lines, 256 words | 4 cycles |
| L3 | 64 sets of 2 lines, 1,024 words | 12 cycles |
| Heap RAM | all 2^AW words | 44 cycles |

The penalties follow from the latency parameters: each level below L1 adds
its latency plus 2 cycles (`L2_LAT=2`, `L3_LAT=6`, `MEM_LAT=30`). They are
model parameters, chosen to resemble the ratios between real cache levels.
Writing back a dirty victim first adds 3 cycles when the level below already
holds the line, and more when that level has to make room in turn.
The sizes are far smaller than real caches so that the default 4,096-word
heap is big enough to overflow them. A level never has more sets than half
the lines in the heap, so very small test heaps shrink the caches.

How a level behaves:

- A read that hits returns the line. A write that hits changes the words
  named by a mask and marks the line dirty. L1 writes one word at a time;
  the lower levels are only ever written whole lines.
- On a miss the level picks a victim in the set: an empty way if there is
  one, otherwise round robin, stepping past the way used most recently. The
  victim is taken out of the cache at once. If it is dirty it is written to
  the level below, and then the wanted line is read from the level below.
- A whole-line write that misses is installed without first reading the old
  line, since all of it is about to be replaced.
- The levels are independent: a line can be in any combination of them. The
  newest copy of a line is always in the highest level that holds it.

### Stride predictor

`rtl/cons64_stride.v` watches the address of every heap access and groups
the accesses into streams:

| Stream | Why |
|---|---|
| One per `CAR`/`CDR` instruction, keyed by its address in the program | A loop that walks a list reads one cell per iteration from the same instruction |
| All heap writes by the program | Nearly all are `CONS` filling the next free cell, whichever instruction allocates |
| The collector's reads and its writes, separately for each half of the heap | It scans and allocates in address order |

For each stream it remembers the last address and the step from the access
before. When the same step repeats, it asks L1 to fetch the line the stream
will reach `PF_DIST` steps ahead (default 2). A step shorter than a line is
rounded up to one line, so the request is always for a different line. It
never predicts across the two halves of the heap.

L1 starts a prefetch only in a cycle with no request from the processor, and
keeps answering hits while the line is on its way. A request that misses
while a prefetch is in flight waits for it to finish first.

This is where cdr-chasing pays off. After a collection a list's cells sit at
consecutive addresses, so a loop walking it has a constant step of one cell
and the predictor stays ahead of it. Before a collection the step keeps
changing and the predictor has nothing to learn.

### Counters

The top level exports counters, also printed by the testbench: requests and
misses at each level (`l1_acc`, `l1_miss`, and the same for `l2` and `l3`),
prefetches started (`pf`), and prefetched lines that were later asked for
(`pf_used`).

### Limits

- `CONS` into a fresh line first reads that line's old contents from memory.
  The predictor hides most of that wait by fetching ahead of the allocation
  pointer, but the read itself is wasted work.
- Only one prefetch can be in flight, and only into L1.
- The collector uses the same caches as the program, and still stops the
  program while it runs.
- The code ROM is not cached.
- L1 is looked up and answers within one cycle. Whether that fits a real
  clock period is unknown until the design is synthesized.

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

### Caches

The caches may change timing and nothing else, and the tests hold them to
that. A test that does not set `CACHE` itself runs five times: once with the
ideal one-cycle heap, where its expectations are checked, and once behind
each of four cache configurations:

| Configuration | Purpose |
|---|---|
| As shipped | The defaults |
| Tiny: 2-word lines, 4 lines in L1 | Even a 64-word heap overflows every level, so lines are evicted all the way down constantly |
| Direct-mapped, 4-word lines | One way per set |
| 4-way, 16-word lines, no predictor | Wide lines, and the caches without prefetching |

Every cached run must end with the same registers, the same printed value,
the same number of instructions and collections, the same list layout, and
no heap invariant failure. The testbench reads heap words through the caches
for this, taking the newest copy from whichever level holds it.

A cache that never hits, or a predictor that never fires, would still give
right answers. So six tests fix a configuration and check counters and
cycle counts instead: `cache_l1`, `cache_l2` and `cache_l3` walk lists sized
to fit one level and not the one above; `prefetch_on` and `prefetch_off` walk
the same in-order list with and without the predictor; `alloc_stream`
allocates from several `CONS` instructions at once.

The fuzzer runs each random program a third time, in the 16-cell heap
behind one of the four cache configurations, and requires it to end exactly
as the uncached run did.

These tests were checked against 26 deliberately broken versions of the
memory system. 24 fail at least one test: among them a cache that drops
dirty lines, ignores tags, writes a victim back to the wrong address, or
overwrites a whole line on a one-word write; a core or collector that ignores
`stall`; a read that is never requested; a predictor that never fires, aims
backwards, or treats each `CONS` instruction as its own stream; and levels
that skip their latency. The two that pass change only timing, by amounts
no test pins down: fetching the old line before a whole-line write, and
predicting across the two halves of the heap.

Not yet covered: random testing at the instruction level (the fuzzer only
produces what the compiler emits), and formal proof.
