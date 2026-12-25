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
| 5 | SCONS | heap address of a cell in secure memory; see [Two worlds](#two-worlds) |
| 15 | FWD | used only by the collector, never visible to programs |

## Registers

Sixteen registers, `r0` to `r15`. `r0` always reads NIL and ignores writes. All
registers are NIL after reset. By assembler convention `r14` is `lr` (return
address) and `r15` is `sp` (the stack, held as a list).

There are two sets of these sixteen, one for each world; see
[Two worlds](#two-worlds). An instruction uses the set of the world it runs
in.

The registers of both worlds, and the `kstate` special register, are the
garbage collector's only roots. Because they are tagged, the collector knows
exactly which ones hold pointers.

A machine built with more than one processor has these registers once for
each; see [Several processors](#several-processors).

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
| 16 | `gc` | collect now: a full collection, with the processor stopped |
| 17 | `lcode rd, addr` | rd = code-tagged pointer to addr |
| 18 | `scons rd, ra, rb` | like `cons`, but the cell is secure and rd is SCONS-tagged |
| 19 | `svc` | normal world only: enter the secure world |
| 1A | `eret` | enter the normal world at the address in `epc` |
| 1B | `mfs rd, special` | rd = a special register |
| 1C | `mts special, ra` | a special register = ra |
| 1D | `getu rd, ra` | rd = the normal world's register ra |
| 1E | `setu rd, ra` | the normal world's register rd = ra |
| 1F | `out ra` | send ra to the console |
| 20 | `xchg rd, ra` | exchange rd with the car of the cell in ra, as one step that no other processor can come between |

Opcodes 18 and 1A to 1F, and `halt`, work only in the secure world.

All jump and branch targets are absolute. Opcode 00 is illegal on purpose, so
running into zeroed memory traps.

Assembler shorthands: `push r` is `cons sp, r, sp`; `pop r` is `car r, sp`
followed by `cdr sp, sp`; `call l` is `jal lr, l`; `ret` is `jr lr`; `spush r`
is `scons sp, r, sp`, a push onto a stack of secure cells.

Fixnum arithmetic wraps at 60 bits without trapping. That is a known gap.

## Traps

A trap in the secure world stops the processor and records a cause. The
same fault in the normal world does not stop anything: it enters the secure
world with the cause in the `cause` special register, and the kernel decides
what happens next.

| Cause | Meaning |
|---|---|
| 1 | type: an operand had the wrong tag |
| 2 | out of memory: the heap is still full after a full collection |
| 3 | illegal instruction |
| 4 | jump: `jr` through a word that is not code-tagged |
| 5 | protection: touched a secure cell from the normal world, or ran the other world's code |
| 6 | privilege: a secure-world instruction in the normal world |
| 8 | not a fault: the normal world executed `svc` |
| 9 | not a fault: the timer ran out |

### Details the tables leave out

The reference model in `verif/model.py` had to be told a few things that
the tables above do not say. They are written down here so that the model
is checked against a document and not only against the hardware.

- **The order in which reasons to stop are considered.** Before an
  instruction is looked at: a pending interrupt, in the normal world; then
  whether the instruction's address belongs to the world executing it
  (cause 5); then whether it is a secure-world instruction in the normal
  world (cause 6). Only then the instruction itself: an operation code
  that is not an instruction, or a special register that does not exist,
  is cause 3; operands are cause 1, 4 or 5. A secure pointer the normal
  world tries to open is cause 5, never cause 1. So a privileged
  instruction with a bad operand in the normal world reports cause 6, and
  any instruction below `seclimit` reports cause 5 there, whatever it is.
- **Nothing completes on a fault.** No register changes, `epc` is the
  address of the instruction, and the timer does not count it.
- **`svc` in the secure world** is an illegal instruction (cause 3), which
  in that world stops the machine.
- **The timer counts instructions that complete in the normal world.** An
  instruction that faults, `svc`, and everything in the secure world do
  not count. Written with n, it interrupts before the instruction after
  the nth; written with 0 it is off. Writing it also drops an interrupt
  that was pending.
- **`eret`** jumps to `epc` and enters the normal world. It does not check
  that `epc` is normal-world code; the next instruction faults if it is not.
- **Widths.** `timer` keeps 32 bits, `epc` 14, `seclimit` 15, `reserve` as
  many as a heap address (`AW`), `cause` 4. A number written to one of
  them loses its upper bits. `li` and `addi` sign-extend their immediate;
  `lsym` does not.
- **Out of memory, exactly.** With one processor, an allocation faults if,
  after a full collection, twice the number of cells the registers of
  both worlds and `kstate` can reach, plus `reserve` when the normal world
  is asking, is not less than half the heap in words. With several
  processors allocating at once the answer can differ by the two cells
  each of the others may be creating.
- **`ulive`** changes only when a full collection ends, and then holds the
  number of cells reachable from the normal-world registers of the
  processor that asked for it.
- **Shared special registers** (`kstate`, `seclimit`, `reserve`) change for every processor at the clock edge at which the writing
  instruction completes. Of two processors writing the same one in the
  same cycle, the lower-numbered one's value stays.

## Why pointers cannot be forged

Only `cons` produces a CONS-tagged word, only `scons` a SCONS-tagged one, and
only `jal` and `lcode` produce a CODE-tagged word, in both cases from an address fixed in the program text.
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
| `car` or `cdr` that loads a pointer into the old space, during a background collection | 2, plus 3 to 6 for the collector to redirect it, after it finishes the step it is on |
| `xchg` | 3: read, then write |

Reset and taken control transfers need one fetch cycle to fill the pipeline.
A taken branch or jump discards the sequential word that was fetched during
execution. A heap operation holds the current instruction until its last cycle.
A `cons` that starts a collection holds the instruction too, and starts again
from the top once the registers have been redirected, so it reads the
updated roots.

While a background collection is running, a heap operation can also wait a
few cycles for the memory port, and a `cons` can wait for the collector to
catch up. See [Collecting in the background](#collecting-in-the-background).

## Heap and collector

The heap is 2^AW words (parameter `AW`, default 12), divided into two equal
semispaces. Allocation bumps a pointer by two words. The collector is a
state machine in `rtl/cons64_gc.v` that shares the heap's single memory port
with the core. It copies the live cells into the empty space (Cheney's
algorithm), after which the old space is free.

There are two kinds of collection. A background collection is the normal
one: it starts when room is getting short and the program keeps running
while it works. A full collection stops the processor until it is done. It
happens when `cons` finds no room at all, and when the program executes
`gc`. If the space is still full after a full collection, `cons` traps.

A full collection goes like this:

1. Flip: the empty space becomes the new active space.
2. Forward each of the normal world's 16 registers. With several
   processors, these are the registers of the one that asked for the
   collection.
3. Scan the copied cells in order, forwarding each word, until the scan
   pointer catches up with the allocation pointer. The number of cells
   copied so far is what the normal world's registers reach. It is kept in
   the `ulive` special register.
4. Forward the secure world's 16 registers, every register of every other
   processor, and `kstate`, and scan again.

Forwarding a word means: if it is a CONS or SCONS pointer into the old space,
copy the cell it points to (unless already copied), leave a FWD word in the
old cell, and replace the pointer with the new address. The pointer keeps
its tag, so a secure cell is still secure after it moves.

### cdr-chasing

With `LINEARIZE=1` (the default), after copying a cell the collector
immediately forwards that cell's cdr before doing anything else. The effect is
that the whole spine of a list is copied to consecutive addresses. A chain
stops at a non-pointer, or at a cell that was already copied, so circular and
shared structure are handled.

`LINEARIZE=0` gives plain breadth-first Cheney order for comparison.

In a full collection, copying a cell along a list takes 6 cycles when its
lines are in L1, and examining a word that needs nothing takes 2.

### Collecting in the background

With `CONCURRENT=1` (the default) a collection starts before the space is
full, and the processor is held only while the 33 roots are redirected: one
cycle for a root that is not a pointer into the old space, five to eight for
one that is. Then the program runs again and the collector does the rest in
the cycles the program leaves the memory port free. This is Baker's
algorithm. Four rules keep the program and the collector out of each
other's way.

**Registers only hold pointers into the new space.** The roots are
redirected before the program resumes. After that the only way an old
pointer could reach a register is by being loaded from memory, so the core
checks every word `car` and `cdr` load. If it is a CONS or SCONS pointer
into the old space, the core does not put it in the register. It hands the
word to the collector and waits. The collector moves the cell, or finds the
forwarding word if it has been moved already, and returns the new pointer.
This is the read barrier. The check is one comparison of the address's top
bit with the current space, and it costs nothing when no collection is
running, because then no word in the live heap points into the old space.
It follows that the program never reads or writes the old space, and that
`eq` on two registers is still a plain comparison.

**The collector works in steps.** A step examines one word of the new
space: it reads the word and, if it points into the old space, moves the
cell and writes the new pointer back. A barrier request is taken between
steps. The program's own memory requests go ahead of the collector's in any
cycle, with one exception: for two cycles of a step the collector is still
using the word it has just read, and the port stays the collector's. So the
program waits at most two accepted requests for the port, and a step that
is itself waiting for a cache miss holds nothing up. The one thing the
program can do to a step in progress is overwrite the word being examined
(`setcar` or `setcdr` on that cell). The collector watches for a write to
that address, and if it sees one it does not write its own result back: the
program's value is newer, and it came from a register, so it already points
into the new space.

**New cells go at the other end.** Copies fill the new space from the bottom
up. Cells the program creates during the collection are taken from the top
down, and are never scanned: they are written from registers. The old space
had some number of words in use at the flip, and no more than that can be
copied, so that much room at the bottom is kept for copies and the program
has the rest. When the collection ends the program goes back to allocating
upward, from the end of the copies.

**The program may not outrun the collector.** The work that may be left is
the words still to copy plus the words still to examine. A `cons` that
would leave less than a fixed fraction of that in free room waits until the
collector has caught up. The fraction is chosen at the flip so that the
rule holds to begin with: a collection that starts with a quarter of the
space free requires one free word for every eight words of possible work.
Each `cons` therefore waits for at most sixteen words of copying or
examining, the collection is always finished before the room runs out, and
what a collection costs the program is spread over its allocations.

A background collection starts when less than a quarter of a space is free
(`START_SHIFT`), not counting the kernel's reserve. If the previous
collection left less than half a space, the next starts when half of what
it left has been used, and the fraction above is larger.

If the previous collection left less than a quarter of a space
(`CROWD_SHIFT`), no background collection starts at all. The program runs
until the space is full and gets a full collection, as it did before there
was a background collector. A background collection needs room to work in,
and the cells the program creates during one survive it even if they die
at once. With three quarters of a space live, it would come round more
often than a full collection, cost more in all, and make the program wait
nearly as long. The next collection that leaves a quarter free turns
background collection on again.

cdr-chasing works differently here. A chase is a step of its own, and it
reads the cdr again instead of using the copy it has, since the program may
have changed it. A barrier request or another root cuts a chase short, and
the ordinary scan picks up what was left. Lists come out less tidily than
after a full collection.

`ulive` is measured only by full collections, which is what `gc` asks for.

`CONCURRENT=0` makes every collection a full one. That is the collector the
design had before, and it is kept as the reference the background collector
is tested against.

#### What this does not do

- It does not make collection cheaper. Cells created during a collection
  survive it even if they die at once, so collections come sooner, and
  each one redirects all 33 roots (32 more for each further processor)
  however little there is to move. In the
  smallest test heaps, of 16 and 64 cells, programs take 20% to 50% more
  cycles than with `CONCURRENT=0`.
- Behind the caches the collector is limited by memory, about one cell
  moved per cache miss, while the program allocates from a line it already
  has. The pacing rule then makes the program wait often. The waits stay
  short, but they add up: see the measurements in the README.
- A full collection still stops the processor: `gc`, a `cons` that finds
  the space completely full, and every collection while more than three
  quarters of a space is live.
- The 33 roots are redirected in one go. That is the longest the processor
  is held when there is room: 50 to 70 cycles in the tests here, with the
  cells in L1.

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

The core and the collector each have a stall input. Whichever of them has a
request on the port that has not been accepted, because L1 cannot answer in
that cycle or because the other one is being served, holds still for that
cycle and keeps asking. The core's instruction register holds with it. The
one that is not asking for memory carries on. Nothing else about the core or
the collector changes, so an L1 hit costs exactly what the heap cost before
there were caches, and the cycle counts under [Core timing](#core-timing)
are the L1-hit case.

When the request on the port changes hands while L1 is fetching a line for
the previous one, L1 finishes the fetch and answers the new request as soon
as it can: at once, if it is a hit.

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
- The collector uses the same caches as the program and takes turns with
  it at the one memory port. What it copies pushes the program's lines out
  of L1, and its misses are not overlapped with the program's.
- The code ROM is not cached.
- L1 is looked up and answers within one cycle. Whether that fits a real
  clock period is unknown until the design is synthesized.

## Two worlds

The processor is in one of two worlds. Reset starts it in the **secure
world**, which can do everything: all the tests and programs written before
there were two worlds run there unchanged. `eret` enters the **normal
world**, where programs run under a kernel. The arrangement is that of a
trusted execution environment such as Arm TrustZone, with one difference
that comes from the tagged architecture: secure memory is marked cell by
cell instead of by address range.

| | Secure world | Normal world |
|---|---|---|
| Registers | its own 16 | its own 16; cannot see the others |
| Cells made by `cons` | read and write | read and write |
| Cells made by `scons` | read and write | hold, copy, compare the pointer; any `car`, `cdr`, `setcar` or `setcdr` is a protection fault |
| Code | below `seclimit` only | from `seclimit` up only |
| `halt`, `scons`, `eret`, `mfs`, `mts`, `getu`, `setu`, `out` | allowed | privilege fault |
| A fault | stops the machine | enters the secure world |

### Entering and leaving

```mermaid
flowchart LR
    subgraph N[Normal world: code from seclimit up]
        P1[Program 1]
        P2[Program 2]
    end
    subgraph S[Secure world: code below seclimit]
        V[Address 1] --> K[Kernel]
    end
    P1 -- svc, timer or fault --> V
    P2 -- svc, timer or fault --> V
    K -- eret --> P1
    K -- eret --> P2
```

The normal world enters the secure world in three ways: it executes `svc`,
the timer runs out, or it faults. All three do the same thing: switch to the
secure world's registers, put the reason in `cause` and the address to
resume at in `epc`, and continue at address 1 (parameter `VECTOR`). That
address is the only way in. `eret` goes back: it switches registers and
jumps to `epc`.

Because each world has its own registers, nothing has to be saved for a
quick call into the kernel and back, and nothing in the kernel's registers
is ever visible to a program. The kernel reads and writes a program's
registers one at a time with `getu` and `setu`.

| Special register | | Contents |
|---|---|---|
| 0 | `epc` | where the normal world resumes; `mts` accepts only a code-tagged word |
| 1 | `cause` | why the secure world was entered; read only |
| 2 | `kstate` | any word. The kernel's root pointer: it survives from one entry to the next and the collector traces it |
| 3 | `timer` | normal-world instructions left before a timer interrupt; 0 is off |
| 4 | `seclimit` | first code address of the normal world. After reset every address is secure |
| 5 | `reserve` | heap words kept back from the normal world |
| 6 | `ulive` | cells the normal world's registers reached at the last full collection; read only |
| 7 | `cpu` | this processor's number, from 0; read only |
| 8 | `ncpu` | how many processors the machine has; read only |
| 9 | `boot` | write only, a code-tagged word: every processor that has not started yet starts there |
| 10 | `kick` | write only, any word: interrupt every other processor |
| 11 | `wait` | write only, any word: go no further until this processor is interrupted |

`kstate`, `seclimit` and `reserve` belong to the machine: with several
processors, a write by one is seen by all. The others are each
processor's own. Registers 7 to 11 are described under
[Several processors](#several-processors).

### Secure memory

`scons` makes a secure cell and returns a pointer tagged SCONS. The rule
that the normal world cannot open such a cell is enforced twice, by two
pieces of hardware that do not share logic:

1. **At the processor.** `car`, `cdr`, `setcar` and `setcdr` look at the
   pointer's tag before anything else, as they always did. In the normal
   world SCONS is not an acceptable tag.
2. **At the memory.** Next to the heap is one bit per cell that says whether
   the cell is secure. It is written when a cell is created, by `scons`,
   `cons` or the collector moving it, and at no other time. Every other
   request from the normal world is checked against it, in front of the
   caches. A request for a secure cell is dropped there and the processor
   faults.

A program can be handed a secure pointer. It is then a sealed box: proof
that the kernel gave it something, which can be stored, passed on and
compared, and which the kernel recognises when it comes back. A program
cannot make one, so the kernel can trust that any SCONS pointer it receives
is one of its own.

The collector moves both kinds of cell. It is hardware and belongs to
neither world. It keeps each pointer's tag and marks the cell's new
location to match.

### Secure code

Code below `seclimit` runs only in the secure world, and code from
`seclimit` up only in the normal world. The check is made on every
instruction, so it does not matter how the program counter got there: a
jump, a call, a return, or a code pointer. A program cannot run kernel code
with its own privileges looking for something useful, and the kernel cannot
be talked into jumping to a program's code with the kernel's privileges.

### The timer

`timer` counts instructions the normal world completes, and interrupts
between two instructions when it reaches zero. It counts instructions and
not clock cycles on purpose: a cache miss or a collection takes time but
does not change which instruction a program is stopped at, so a system of
several programs behaves identically whatever the memory system is doing.
The tests rely on this. It holds for one processor. With several, which of
them reaches the memory or the kernel first is a matter of clock cycles, and
only what each program computes stays the same.

### Memory for the kernel

Two things let a kernel survive a program that fills the heap.

`reserve` keeps that many words back. In the normal world `cons` reports the
heap full while they are still free, so the out-of-memory fault arrives with
room for the kernel to handle it.

`ulive` tells the kernel how much a program holds. A full collection visits
the normal world's registers first and counts what it copies before turning
to anything else. To weigh a program that is not running, a kernel puts its
saved registers in place with `setu`, executes `gc`, which is always a full
collection, and reads the count.

The reserve is also kept out of the room a background collection gives the
program, so a kernel entered in the middle of one finds its words there.

### What this does not do

- Nothing is encrypted, measured or attested. The code ROM is trusted as
  it is.
- The caches are shared by both worlds and by all programs, and a program
  can time its own memory accesses. Nothing here addresses side channels.
- Programs share one heap. They are kept apart by the fact that pointers
  cannot be forged, not by separate memory: a program can reach exactly the
  cells it made or was given. A message passes a pointer, so sender and
  receiver then share those cells.
- There is one secure world and one kernel in it. The kernel is not
  protected from itself.

## Several processors

The parameter `NCPU`, from 1 to 8, says how many processors the machine
has. The default is 1, and that machine is, cycle for cycle, the one
described so far. With more, the processors are equals on one heap:

| Each processor has its own | All processors share |
|---|---|
| The 16 registers of each world | The code ROM |
| Program counter and current world | The heap, its caches and the stride predictor |
| `epc`, `cause`, `timer` | The collector and the allocation pointer |
| | The record of which cells are secure |
| | `kstate`, `seclimit`, `reserve` |

There is no master. Any processor can be in either world, and all of them
enter the secure world at the same address. Everything that keeps them out
of each other's way is in `rtl/cons64_top.v`.

![What each processor owns, what keeps the processors apart, and what they share](multiprocessor.svg)

The diagram shows three processors for any number from 1 to 8. The middle
band is the logic in `rtl/cons64_top.v`, which the sections below describe.

### Starting

Processor 0 starts at reset. The others do nothing until some processor
writes a code address to `boot`. Every processor that has not started yet
then begins there, in the secure world, with all its registers NIL. A
program that never writes `boot` runs on processor 0 alone and cannot tell
how many others there are, except by reading `ncpu`.

`cpu` is how a processor tells itself from the others when they all run the
same code.

### One way into memory

The heap memory system answers one request each cycle. The processors take
turns, starting each time from the one after the last served. A processor
whose request has to wait is held exactly as it is by a cache miss.

The collector takes the cycles no processor uses, as it does with one. It
goes first in two cases: for the two cycles of a step in which it still
needs the word it has just read, as before, and whenever some processor is
waiting for it. That second rule is new. One processor waits for a
collection to start, or for a pointer to be redirected, or for the
collector to catch up, while the others keep the memory busy; without the
rule the collector they are all going to need would never get a turn.

Two operations are longer than one request, and the arbiter keeps each of
them whole:

- **Creating a cell** is two writes, the car and then the cdr, to the
  address the allocator currently offers. From a processor's first write to
  its second, no other processor may begin a cell: it would be writing to
  the same address.
- **`xchg`** reads a word and then writes it. From the read to the write no
  other processor is served at all.

### XCHG

`xchg rd, ra` puts the car of the cell `ra` points to in `rd` and the old
`rd` in the car, and no other processor's read or write can fall between
the two. It works in either world and is checked like `car` and `setcar`:
anything but a cell is a type trap, NIL included, and a secure cell in the
normal world is a protection fault that leaves the cell unchanged. What it
reads is a pointer like any other and goes through the read barrier.

It is what a lock is made of:

```asm
take:
    li   r2, 1
    xchg r2, r1             ; r1 = the lock, a cell whose car is NIL when free
    bntag r2, nil, take     ; somebody else got there first
    ...                     ; one processor at a time
    setcar r1, r0           ; give it back
```

### Starting a collection

A collection begins by redirecting every register of every processor, and
a processor in the middle of an instruction has addresses in places that
are not registers. So every processor has to be between two instructions
when the collector starts.

The processor that needs the collection asks and waits. The others are told
to hold: each finishes the instruction it is on and stops before the next.
When all have stopped, the collector starts. They stay stopped until the
collector lets the program go on, which is at the end of a full collection
and, for a background one, as soon as the roots are redirected.

If several ask in the same cycle they are served in turn: the one chosen is
the next in number after the processor whose collection ran last, and the
others ask again afterwards if they still need to. When the
lowest-numbered always won, a processor that allocates in a loop could
keep another's `gc` instruction waiting for as long as the loop ran. The
random testbench found exactly that; see
[Random instructions against a model](#random-instructions-against-a-model).

A second rule is a precaution. A processor that found the collector busy
and waited for it takes one cycle, once it is free, to come back and ask.
No request is accepted in that cycle, so that a processor which asks the
moment the collector is free cannot be ahead of it every time. No test
here has needed this rule: the program that exposed the first problem
runs the same with and without it, and two attempts to write a program
that depends on it did not produce one.

The roots are the asking processor's normal-world registers first, then
every other register of every processor, then `kstate`. `ulive` therefore
measures the program on the processor that asked, which is the one a kernel
there has just put in place. `kstate` is one root: the collector redirects
it once and every processor's copy gets the new value.

During a background collection the read barrier answers one processor at a
time. The others wait their turn like any processor waiting for a pointer.

Redirecting the roots is the one stop a background collection makes, and
it is now a stop of every processor for 32 more registers each: about one
cycle for each register that holds no pointer into the old space, with the
ideal heap. The tests that run on one processor wait 42 to 81 cycles at
most there, and 32 more for each processor added, started or not.

### Interrupting and sleeping

`mts kick, r` makes a timer interrupt pending on every other processor.
One that is in the normal world enters the secure world before its next
instruction, with cause 9, as if its own timer had run out. One that is in
the secure world takes it when it next leaves.

`mts wait, r` holds the processor at that instruction until an interrupt is
pending for it, and then uses it up and goes on. A waiting processor makes
no requests of the memory, so the others have it to themselves. A kernel
puts a processor with nothing to do to sleep this way and wakes it with
`kick`.

Both ignore the value written, and both are for the secure world only, like
every special register.

### Stopping

`halt` on any processor, or a fault in the secure world on any processor,
stops them all: the others finish their instruction and hold. The machine's
result is what the processor that stopped it has in `r1`.

### What this does not do

- **It does not make memory faster.** There is one port, and behind it one
  set of caches. Work that stays in registers runs on four processors four
  times as fast. Work that calls functions or builds lists does not: every
  stack frame and every cell goes through the port, and the collector that
  cleans up after all of them is still one state machine. See the
  measurements in the README. Behind the caches such work is slower on
  four processors than on one.
- **The processors spoil each other's locality.** They allocate from one
  pointer, so the cells of two lists built at the same time alternate in
  memory, and four stacks and four allocation streams share an L1 of 64
  words. One processor's miss holds up all of them.
- **Every collection stops every processor**, for its whole length if it is
  a full one, and otherwise while the roots are redirected.
- **Timing decides the order of events.** With one processor the timer
  counts instructions and a run is the same whatever the memory does. With
  several, two programs that share data can see each other's changes in
  any order, and a system's output can come out in a different order from
  one cache configuration to the next.
- **A wait for memory has no fixed limit.** Requests for a collection are
  served in turn, but a turn is a whole collection, and a processor that
  needs a cell can wait through several of them. The longest wait seen in
  random testing was 20,341 cycles, for one `cons` on three processors
  behind the slowest caches with a collection started at every allocation
  (`GC_EAGER`, a setting meant for testing), while a second processor kept
  allocating. Why that one took so long has not been analysed. In the other configurations with several processors the
  longest was 2,139 cycles.
- **`kick` cannot pick a processor.** It interrupts all the others.
- **A lock built from `xchg` is not fair.** Whoever tries at the right
  moment gets it.

## Verification

`make test` runs every program in `tests/` through Icarus Verilog. Each program
states its expected outcome in `; expect:` comments.

The testbench also checks a heap invariant at the end of every collection:
every CONS or SCONS word in a register of either world, in `kstate` or in
the live heap must point to an even address inside the live part of the
active space, no FWD word may remain, and the memory's record of whether the
cell is secure must agree with the pointer's tag. The live part is the
copies at the bottom of the space and, after a background collection, the
cells the program created at the top.

A second check runs every time an instruction finishes, collection or no
collection: no register of either world, and not `kstate`, may hold a
pointer outside the active space. That is the rule the read barrier exists
to keep.

The tests were checked against deliberately broken versions of the design
(a collector that ignores forwarding words, skips the scan phase, or forwards
pointers twice; a core that skips a tag check, reads the wrong slot, or
compares unsigned). Each broken version fails at least one test.

Compiled Lisp is checked a second way. `tools/lispi.py` is a reference
interpreter for the language, and `tools/fuzz.py` generates random programs
and requires the simulated processor and the interpreter to print the same
value, both with the default heap and with a 16-cell heap that forces
collections in the middle of compiled code. See [LISP.md](LISP.md).

### Background collection

How far a background collection has got when the program does something
depends on timing, and none of it may show. So a test that does not set
`CONCURRENT` itself is run four more times: with the collector that stops
the processor, with that collector behind the tiny caches, with a
background collection going on all the time (`GC_EAGER=1`, which starts
the next one the moment the last one ends), and with that behind the tiny
caches. Every run must give the same printed value, the same non-pointer
registers, the same number of instructions, lists of the same length and
the same console output. Pointers are compared by what they point to: the
addresses differ from run to run and are allowed to.

With `GC_EAGER=1` a collection is in progress during nearly every
instruction, including the kernel's, so the read barrier, the shared memory
port and writes into cells that are being moved are exercised by every test
in the suite, not only by the ones written for them. Those are `bg_barrier`
(loads of pointers to cells not yet moved), `bg_mutate` and `lisp/churn`
(a list reversed in place while it is being moved), `bg_pause` and
`bg_pause_off` (600 live cells: no wait longer than 100 cycles, against at
least 3,000 when the processor is stopped), `bg_then_gc` (`gc` during a
background collection), `bg_crowded` (the fall-back to full collections)
and `bg_wall` (the room runs out in the cycle a background collection
ends).

Both fuzzers do the same with random programs. `tools/fuzz.py` runs each
one again in the default heap with a background collection going all the
time, and in the 16-cell heap with either that or the stopping collector;
half of its runs behind caches collect all the time too. `tools/fuzz_os.py`
runs every other system of three processes a second time: behind caches,
collecting all the time, or with the stopping collector.

The collector that stops the processor is the reference. Before the
background collector was given any speed-ups of its own, the design built
with `CONCURRENT=0` was compared with the previous version of the hardware
over every test and every cache configuration, 133 runs, and matched it in
every result field, cycle counts and cache counters included.

These tests were checked against 35 deliberately broken versions of the
new logic. 33 fail at least one test. Among them: no read barrier, or one
that ignores secure pointers, answers early or returns the old pointer; a
root left out of the first pass; the memory port not held for the
collector while it still needs the word it read, or held when it should
not be; a collector that overwrites a word the program has just changed;
new cells placed in the room kept for copies; the allocation direction
switched in the middle of a `cons`; no pacing; a `gc` that does not wait
for the collection in progress; and a full collection requested while a
background one is still finishing. The last of these passed every test at
first, and `bg_wall` was written to catch it. The two that still pass
change timing and list layout and nothing a program can see: one chases a
list's cdr without a break, as a full collection does, and the other leaves
a flag set so that a chase sometimes gives up a write that the scan makes
later anyway.

### Caches

The caches may change timing and nothing else, and the tests hold them to
that. A test that does not set `CACHE` itself is run once with the ideal
one-cycle heap, where its expectations are checked, and once behind each of
four cache configurations:

| Configuration | Purpose |
|---|---|
| As shipped | The defaults |
| Tiny: 2-word lines, 4 lines in L1 | Even a 64-word heap overflows every level, so lines are evicted all the way down constantly |
| Direct-mapped, 4-word lines | One way per set |
| 4-way, 16-word lines, no predictor | Wide lines, and the caches without prefetching |

Every cached run must end with the same printed value, the same
non-pointer registers, the same number of instructions, lists of the same
length, and no heap invariant failure. With the collector that stops the
processor, where timing decides nothing, it must also end with the same
pointers, the same number of collections, the same number of cells copied
and the same list layout; that is checked for every test behind the tiny
caches, and behind all four for the tests that set `CONCURRENT=0`. The
testbench reads heap words through the caches for this, taking the newest
copy from whichever level holds it.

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

### Two worlds and the kernel

The protection rules are tested at three levels.

**The hardware alone.** Seventeen assembly tests each play a small kernel and
a program against each other: every way to open a secure cell, every
privileged instruction, every way into kernel code, the timer, the reserve,
the collector's count, and the collector's roots in both worlds. `prot_cell`
runs three times, with both checks on secure memory and with each one alone,
to show that either is enough by itself. `prot_cell_off` runs it with
neither, and expects the secret to be read: a test of the tests.

**The testbench.** Independently of what any program observes, the
testbench counts every request from the normal world that reaches a secure
cell. Any test fails if that count is not zero. At the end of each
collection it also checks that every cell's secure bit agrees with the tag
of every pointer to it.

**Whole systems.** `tests/os/` has eleven for one processor: honest programs, hostile ones in
assembly, forged boxes, stolen boxes, a program that fills the heap, and one
that fills it and then waits. Like every other test they run with the
ideal heap and with four cache configurations, and must come out the same
each time, console output included.

`tools/fuzz_os.py` checks the one property that is hard to test by hand:
that being interrupted changes nothing. It takes three random programs,
runs them as processes with a time slice chosen at random from 1 to 400
instructions, and requires each to end with exactly the value the reference
interpreter computes for it alone. One program in five is given a faulting
last line, and must be ended for that fault without disturbing the others.

These tests were checked against 47 deliberately broken versions: 39 of the
hardware and 8 of the kernel. 45 fail at least one test. Among them: either
check on secure memory removed; a privileged instruction left unchecked;
either world allowed to run the other's code; registers shared between the
worlds; a timer that counts cycles; a collector that forgets a root, drops
the secure tag, or miscounts; a kernel that opens anyone's box, trusts a
forged one, or ends the wrong program when memory runs out. The two that
pass do not change what the machine does: one writes a bit that the next
cycle overwrites, the other removes a condition that is always true.

### Several processors

One processor first: with `NCPU=1` the machine has to be the machine it
was. Before anything else was tested, that build was compared with the
previous version of the hardware over every test then in the suite, with
the default collector, with `CONCURRENT=0` and with `GC_EAGER=1`: 447 runs,
and every result field matched, cycle counts and cache counters included.
Built with two or four processors of which only the first is ever started,
the same runs differ in timing alone, by the extra registers each
collection has to redirect.

That comparison is now part of every run of the suite. A test that does
not set `NCPU` itself is run four more times: on two processors, on four,
on two with the collector that stops them, and on three behind the tiny
caches with a collection going all the time. A bare program never starts
the other processors, and must come out as it did on one, to the
instruction. A system under the kernel uses them all. Then timing decides
which process runs where and when, so the order in which processes end and
the number of instructions may change; what each process ends with may
not, and neither may the console's lines, compared without their order.
The two checks at the top of this chapter, on the heap after every
collection and on every register after every instruction, cover the
registers of every processor.

Twenty-five tests were written for this:

- `xchg`, `trap_xchg`, `xchg_gc` (the value XCHG loads goes through the
  read barrier), and `xchg_prot` three times over, with both checks on
  secure memory and with each alone.
- `trap_boot` and `wait_priv`, and more cases in `special_ro`: the new
  special registers and who may use them.
- `mp_boot`; `mp_lock`, where four processors add to one counter 300 times
  each under a lock made from XCHG and the counter ends at 1,200; `mp_gc`,
  where four processors allocate in one small heap and each keeps a list
  that must survive; `mp_shared`, where three read one list while the
  collector moves it; `mp_halt`, `mp_trap` and `mp_oom` for the ways the
  machine stops; `mp_kick`, `mp_kick_self` and `mp_wait`; `mp_ulive`, where
  the collector's count has to be about the processor that asked; and
  `mp_starve`, which has a limit on cycles that is only met if the
  collector goes first when a processor is waiting for it.
- Five systems in `tests/os/`: `smp_four`, four programs that must finish
  in 300,000 cycles and take about 700,000 on one processor; `smp_crowd`,
  six programs on three processors with a time slice of seven
  instructions; `smp_messages`; and `smp_oom` and `smp_oom_two`, where one
  and two programs run out of memory while the other processors are busy.

Both fuzzers use more processors too. `tools/fuzz.py` runs each random
program on two, three or four processors at once, every processor with its
own copy, in the default heap and again in a heap of 64 cells where the
copies allocate and collect on top of each other; every copy must end with
what the interpreter says. The last run of 479 programs made 958 such
runs. `tools/fuzz_os.py` runs every system of three processes again on two
to four processors: 100 systems in the last run. Neither found a
difference.

These tests were checked against 26 deliberately broken versions, 22 of
the hardware and 4 of the kernel. All 26 fail at least one test. Among
them: XCHG without its lock, without the read barrier, or without the
check on secure cells; two processors creating cells at once; a collection
that starts without waiting for the other processors, or lets them go
before every root is redirected; only the first processor's registers
used as roots; a read barrier's answer delivered to every processor; the
shared registers not shared; `boot` restarting a processor that is
running; `wait` that does not wait; an arbiter that always prefers the
lowest processor; and a kernel that takes no lock, weighs programs while
others are still running, loses a message for a process that is running,
or leaves an idle processor marked as busy.

Four of the 26 passed every test at first, and each got a test of its own.
The check on secure cells in XCHG was hidden behind the other check on
secure memory, which is why `xchg_prot` now runs with each alone. A
processor interrupted by its own `kick` only entered the kernel once more
than it needed to (`mp_kick_self`). A collector that never goes ahead of
the processors is only slower (`mp_starve`). And the count of live cells
taken from the first processor instead of the one that asked went
unnoticed because in every whole-system test the kernel happened to weigh
programs on the first processor, or to end the program that asked
(`mp_ulive`).

### Random instructions against a model

Everything above runs programs someone wrote, or programs the compiler
produced. `verif/` is a second testbench of the other kind, written with
[cocotb](https://www.cocotb.org): it generates random programs out of
single instructions, most of which no compiler would emit, and checks the
hardware after every one of them against a model that shares no code with
it.

**The model** (`verif/model.py`) has no pipeline, no memory port, no caches
and no collector. Its heap is a set of Python objects, so a pointer is an
identity and not an address, and "is the heap full" is a count of what the
registers can reach.

**The generator** (`verif/gen.py`) builds a whole system each time: a
kernel entry that survives faults, timer interrupts and system calls, a
normal-world program, and the same again for every processor. It knows the
tag of what each register holds, so it can make an instruction legal or
make it fault on purpose. Depending on the program, up to three
normal-world instructions in ten are mistakes: a wrong tag, a privileged
instruction, a jump into the other world's code, a secure pointer opened
from outside.

**The comparison** (`verif/test_cons64.py`) happens every time a processor
completes an instruction, enters the kernel, or stops: the program counter,
the world, all 32 registers, the special registers, the cause, and the
console output must be what the model says. Pointers are compared by what
they point to: two registers hold the same address in the hardware exactly
when they hold the same cell in the model. From time to time, with the
collector idle, the heap itself is compared: in the configurations without
caches it is walked from the registers and every cell must hold what the
model's does and be marked secure or not as the model's is. Behind the
caches the newest content of a cell can be in any of three levels, so
there only the secure marks of the cells the registers point to are
compared, and a wrong word in the heap is caught when a program loads it.

**Coverage.** `verif/cover.py` lists 1,365 things that have to be seen
before a run counts, at two levels.

At the level of the instruction set, 786 of them: every one of the 64
opcode values, 32 of which are not instructions; every register number in
each of the three register fields; every instruction in each world; every
fault from every instruction that can raise it; every combination of
operand tags for arithmetic and for the cell instructions; branches taken
and not taken; every special register read and written.

At the level of the hardware, 579, each counted against the module it
exercises. Most of these are an instruction crossed with something a
module does:

| Module | What each instruction is crossed with |
|---|---|
| `cons64_core` | The states of the processor the instruction can pass through (`car` in LOAD and in BAR, `xchg` in XW, `cons` in CONS2, GCWAIT, GCCHK and GCIDLE, and so on), and a fetch after each instruction that changes the program counter |
| `cons64_gc` | Completing with the collector idle and during a background collection (`gc` itself completes only as its own collection ends); `cons`, `scons` and `gc` asking for a collection, for each reason; an allocation made to wait for the collector to catch up; a write to the very word a collector step is working on |
| `cons64_memsys`, `cons64_cache` | Each kind of heap access (the read of `car`, `cdr` and `xchg`; the write of `setcar`, `setcdr` and `xchg`; the two writes of `cons` and of `scons`) answered by the first level, by a line the predictor fetched ahead, by the second level, by the third, and by the heap itself |
| `cons64_stride` | Each kind of access starting a stream, coming back to the same address, repeating its step, changing its step, and firing a prefetch |
| `cons64_top` | Each kind of access taken at once, and waiting for another processor's turn, for the collector and for another processor's exchange; the first write of a new cell waiting for another processor's half-made cell; a collection asked for by `cons`, `scons` and `gc` that starts at once, after the others have stopped, and together with another processor's request; every instruction with the processor held in front of it for a collection; every instruction on a processor other than the first |

The rest of the 579 belong to no one instruction: every pair of
consecutive event kinds that can occur, every state of the processor, the
collector and each cache level, each kind of collection, the read barrier,
and what several processors can do to each other.

A bin nothing reached is a hole, and a hole fails the run. Some crossings
are left out of the plan because the hardware cannot produce them, and the
bench fails if one of them happens after all: the second write of a `cons`
is never the first use of a prefetched line, since the first write has
just used it, and the write of an `xchg` never waits for another
processor, since the port is locked to it. One bin is waived, with the
reason in `verif/waivers.py`: the first-level cache never claims an entry
without reading it, because it is only ever written one word at a time.

`make cocotb` runs 2,050 programs on 19 configurations of the hardware:
with and without caches, three cache geometries, the collector in each of
its three modes, each check on secure memory alone, a heap of 16 cells,
two, three and four processors, and lists built and walked behind the
smallest caches. The last run: 2,902,941 events compared over 11,255,685
clock cycles, 5,820 comparisons of the whole heap and 3,146 of the secure
marks alone, no mismatch, 1,364 of 1,365 bins hit, the one waived, none
missing. Every run prints the count for each instruction against each
module, bins planned or, where some are missing, how many were hit:

| Instruction | Instruction set | `core` | `gc` | `memsys`, `cache` | `stride` | `top` | All |
|---|---|---|---|---|---|---|---|
| `halt` | 2 | 2 | 2 |  |  | 2 | 8 |
| `li` | 8 | 1 | 2 |  |  | 2 | 13 |
| `lsym` | 4 | 1 | 2 |  |  | 2 | 9 |
| `mov` | 15 | 1 | 2 |  |  | 2 | 20 |
| `add` | 44 | 1 | 2 |  |  | 2 | 49 |
| `sub` | 44 | 1 | 2 |  |  | 2 | 49 |
| `mul` | 44 | 1 | 2 |  |  | 2 | 49 |
| `addi` | 16 | 1 | 2 |  |  | 2 | 21 |
| `cons` | 17 | 5 | 5 | 9 | 8 | 14 | 58 |
| `car` | 28 | 3 | 3 | 5 | 5 | 6 | 50 |
| `cdr` | 28 | 3 | 3 | 5 | 5 | 6 | 50 |
| `setcar` | 25 | 1 | 3 | 5 | 4 | 6 | 44 |
| `setcdr` | 25 | 1 | 3 | 5 | 4 | 6 | 44 |
| `jmp` | 2 | 2 | 2 |  |  | 2 | 8 |
| `jal` | 3 | 2 | 2 |  |  | 2 | 9 |
| `jr` | 16 | 2 | 2 |  |  | 2 | 22 |
| `beq` | 14 | 2 | 2 |  |  | 2 | 20 |
| `bne` | 14 | 2 | 2 |  |  | 2 | 20 |
| `blt` | 51 | 2 | 2 |  |  | 2 | 57 |
| `btag` | 48 | 2 | 2 |  |  | 2 | 54 |
| `bntag` | 48 | 2 | 2 |  |  | 2 | 54 |
| `gc` | 2 | 3 | 2 |  |  | 5 | 12 |
| `lcode` | 3 | 1 | 2 |  |  | 2 | 8 |
| `scons` | 16 | 5 | 5 | 9 | 8 | 14 | 57 |
| `svc` | 2 | 1 | 2 |  |  | 2 | 7 |
| `eret` | 2 | 2 | 2 |  |  | 2 | 8 |
| `mfs` | 12 | 1 | 2 |  |  | 2 | 17 |
| `mts` | 63 | 1 | 2 |  |  | 2 | 68 |
| `getu` | 9 | 1 | 2 |  |  | 2 | 14 |
| `setu` | 9 | 1 | 2 |  |  | 2 | 14 |
| `out` | 8 | 1 | 2 |  |  | 2 | 13 |
| `xchg` | 32 | 4 | 4 | 9 | 9 | 8 | 66 |
| not an instruction | 4 | 1 | 2 |  |  | 2 | 9 |
| not one instruction's | 128 | 131 | 52 | 26 of 27 |  | 26 | 363 of 364 |
| all | 786 | 191 | 130 | 73 of 74 | 43 | 141 | 1364 of 1365 |

The one missing under `memsys` is the waived bin.

**Regression.** `verif/baseline.json` is the coverage of that run: how
often each bin was reached, and the code coverage of each file in the
table below. Every whole run is compared with it. A bin the baseline
reached and the run did not fails the run, even if the plan no longer
lists it, so a bin cannot be dropped from the plan unnoticed. So does a
file whose line, branch or condition coverage has gone down. A bin reached
less than a quarter as often as before is reported and does not fail.
The baseline changes only when someone runs `make baseline`, and the
change is then a diff to review. A seed gives the same program every time
and the two simulators agree to the cycle, so the comparison has no noise
in it. The counts were recorded with Python 3.14; a version of Python
whose random number generator chooses differently would write different
programs, and the baseline would have to be recorded again there.

`make coverage` runs the same under Verilator, which also measures how
much of the hardware's source the programs exercised. The two simulators
agree to the event and to the clock cycle. A point counts as reached if
any instance of a module reached it in any configuration:

| File | Lines | Branches | Conditions | Bits toggled |
|---|---|---|---|---|
| `cons64_core.v` | 95 of 96 | 105 of 106 | 118 of 118 | 91.8% |
| `cons64_gc.v` | 39 of 41 | 64 of 68 | 111 of 114 | 77.4% |
| `cons64_top.v` | 19 of 20 | 47 of 48 | 350 of 365 | 87.0% |
| `cons64_memsys.v` | 8 of 8 | 10 of 10 | 34 of 35 | 87.1% |
| `cons64_cache.v` | 13 of 18 | 42 of 46 | 80 of 122 | 90.8% |
| `cons64_stride.v` | 3 of 3 | 30 of 30 | 30 of 30 | 96.1% |
| all | 177 of 186 (95.2%) | 298 of 308 (96.8%) | 723 of 784 (92.2%) | 88.2% |

Verilator counts a block of statements as one line, so these are counts of
blocks. The nine never reached: the `default` arm of each of the four
state machines, which no state leads to; four in two functions of the
cache that exist only for the other testbench (`tb/tb.v` uses them to look
for a line in the caches, and this bench compares heap contents only
where there are no caches); and the collector's answer to a read barrier
that turns out to have nothing to do. Most of the conditions never seen
are in those two functions. The rest: a cache written a whole line at a
time without reading it first, which is the waived bin; the collector
built with `LINEARIZE=0`, which no configuration here does; and the
memory's check on secure cells firing for a processor other than the
first, because the configuration that relies on that check alone has one
processor.

**What it found.** One fault in the hardware. A processor's `gc`
instruction made no progress for 52,924 cycles, on three processors with
a collection started at every allocation. When several processors asked
for a collection in the same cycle the lowest-numbered always won, so a
processor allocating in a loop could keep another waiting for as long as
it liked. Requests are now served in turn ([Starting a
collection](#starting-a-collection)): the same program's longest wait is
3,048 cycles, and `tests/mp_gc_turn.s` fails on the hardware as it was,
with 41 collections where 2 are enough. The other 103 tests pass as
before, and the suite's table of cycle counts is the same in every row but
one: `mp_gc` behind the caches now takes 88,906 cycles instead of 88,910.

The points the model needed and this document did not state are now
listed under [Details the tables leave out](#details-the-tables-leave-out).

**Does it notice a broken design?** `verif/mutants.py` makes 43
copies of the hardware, each with one thing broken (an instruction that
skips a tag check, a comparison that is unsigned, a check on secure memory
removed, a collector that loses the secure mark, a cache that forgets a
write, and so on) and runs the bench on each: 41 programs, then 205, then
820, stopping at the first mismatch. It reported 42 of them, none needing
more than the 205, and did not report the unchanged hardware. Among the
42 is the fault above put back. The one it missed is an `xchg` that lets another
processor in between its read and its write: that needs two processors
exchanging with the same cell at the same time, which did not happen in
820 random programs. The hand-written tests catch it ([Several
processors](#several-processors-1)).

That design gets every answer right in all 2,050 programs and still fails
the regression, on coverage: ten bins the baseline has are never reached,
because no access ever waits for another processor's exchange, and one
thing happens that the plan rules out, the write of an `xchg` waiting its
turn. The column for `cons64_top` reads 131 of 141. This shows that the
lock has stopped doing anything; it is not a check that an exchange is
atomic. A second design of the same kind, a stride predictor that never
fires, cannot be wrong at all: it only makes the caches slower. It too
has no mismatch, and loses 19 bins, 10 under `cons64_stride` and 9 under
the caches. `verif/mutants.py --coverage` runs both.

What the model cannot decide is listed in its header: with several
processors, whether an interrupt from another processor lands before or
after the instruction under way, and whether the heap is full when two
allocate in the same few cycles. There the model knows which answers are
possible and accepts the hardware's if it is one of them.

### Compositional formal proof

`formal/` adds a machine-checked layer using the AssertALL flow
([arXiv:2612.32439v1](https://arxiv.org/abs/2612.32439v1)); see
[formal/README.md](../formal/README.md). Each of the six modules in `rtl/`
has a pure functional specification and a clocked design-faithful model in
Lean 4, with a Lean proof (zero `sorry`s, standard axioms only) that the
model refines its specification:

- **Collector invariants (`Gc.lean`).** Bottom copies and top concurrent
  allocations never collide (`scan_off <= free_off <= ufloor <= atop_off <= HALFA`
  while `amode` is set, and `scan_off <= free_off <= atop_off <= HALFA`
  after `G_DONE` while `atop_off` retains concurrent cells until the next
  flip), `slow` maintains the Baker work-to-room bound after every permitted
  allocation, `dirty` suppresses collector write-backs to mutated cells, and
  every copy or scan step decreases the remaining work measure.
- **Core and memory invariants (`Core.lean`, `Cache.lean`, `Memsys.lean`, `Stride.lean`).**
  Both worlds' `r0` stay `NIL`, ALU and immediate instructions never forge
  pointer tags, fault and interrupt checks follow the documented priority
  order, the read barrier diverts every old-space pointer to `S_BAR`, cache
  sets never hold duplicate valid tags, and L1's one-hot write mask is proved
  never to be all-ones for `LINE_WORDS >= 2` (discharging the single waived
  coverage bin in `verif/waivers.py`).
- **Multiprocessor top-level rules (`Top.lean`).** Proves single-port mutual
  exclusion and collector priority, two-write cell creation atomicity,
  inductive `XCHG` lock exclusivity across cores, the GC stop-the-world park
  handshake, `sec_map` normal-world blocking, and global stop on `halt` or a
  secure-world fault. It also proves that `!wish_any` in `start_now` is
  already implied by `all_parked`, while `!wish_any` in `C_IDLE` is the
  active guard against `cinit` capture.

SystemVerilog assertions and port-only assumptions are generated mechanically
from the compiled Lean binary and checked on `rtl/*.v` with SymbiYosys and
Bitwuzla (`cons64_stride` unbounded by k-induction; the other five modules
clean under BMC at depths 12 to 36 on reduced heap and cache sizes). Five
safeguards check the link between Lean and Verilog, including port-only
empty-box compilation and 6,000-vector translation validation against Lean's
evaluator. Running `make formal-mutants` catches all 44 broken designs in
`verif/mutants.py`, including `xchg-without-lock` and `predictor-never-fires`.

### Still not covered

In the random programs each processor still builds its own lists, and
nothing tests for information leaking through timing. Toggle coverage is
reported and not closed. On five of the six modules the SymbiYosys checks on
the Verilog are bounded (depths 12 to 36 at `AW=5, NCPU=1..2`) rather than
unbounded proofs at full 12-bit heap width, and the Lisp kernel's software
spinlock in `os/kernel.lisp` is tested by `fuzz_os.py` rather than proved in
Lean.
