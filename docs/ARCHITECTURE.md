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
2. Forward each of the normal world's 16 registers.
3. Scan the copied cells in order, forwarding each word, until the scan
   pointer catches up with the allocation pointer. The number of cells
   copied so far is what the normal world's registers reach. It is kept in
   the `ulive` special register.
4. Forward the secure world's 16 registers and `kstate`, and scan again.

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
  each one redirects all 33 roots however little there is to move. In the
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
The tests rely on this.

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

**Whole systems.** `tests/os/` has eleven: honest programs, hostile ones in
assembly, forged boxes, stolen boxes, a program that fills the heap, and one
that fills it and then waits. Like every other test they run five times,
with the ideal heap and four cache configurations, and must come out the
same each time, console output included.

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

### Not covered

Random testing at the instruction level (the fuzzers only produce what the
compiler emits), random hostile programs, and formal proof. Nothing here
tests for information leaking through timing. The background collector's
correctness rests on the two checks above and on comparing runs; the
argument that the pacing rule always finishes a collection in time is
written in `rtl/cons64_gc.v` and is not checked mechanically.
