# cons64

A small Lisp processor in Verilog: 64-bit tagged words, cons-cell memory, a
garbage collector built into the hardware that works while the program
runs, a three-level cache with a stride predictor in front of the heap, and
a secure world that a small operating system kernel runs in. It can be built
with up to eight processors on the one heap. It comes with a compiler for a small Lisp,
so you can write programs like this and run them on the simulated chip:

```lisp
(defun insert (x l)
  (cond ((null l) (list x))
        ((<= x (car l)) (cons x l))
        (t (cons (car l) (insert x (cdr l))))))

(defun isort (l acc)
  (if (null l) acc (isort (cdr l) (insert (car l) acc))))

(isort '(31 4 15 9 26 5 3 58 9 7) nil)     ; => (3 4 5 7 9 9 15 26 31 58)
```

It is a new design in the tradition of the MIT CADR, SCHEME-79 and the Symbolics
machines. It reuses none of their code. The goal is to keep what made those
machines elegant, and to fix the things that have aged badly.

## Status

**Early, simulation only.** The design passes its test suite in Icarus Verilog
and is clean under `verilator --lint-only -Wall`. A second, random
testbench compares it instruction by instruction with a reference model
until a coverage plan of 1,365 bins is closed, counted for each
instruction against each module of the hardware and compared with a
recorded baseline on every run; see
[Verification](docs/ARCHITECTURE.md#random-instructions-against-a-model). Its smallest
configuration has been placed and routed in the SKY130 process, to look at
and not to fabricate; see [layout/](layout/README.md). It has not been run
on an FPGA. The cache latencies are model parameters, not measurements of
real memory. The Lisp is a small subset with no closures, strings or
division yet; [docs/LISP.md](docs/LISP.md) lists what is and is not there.
The kernel is small too: several programs, time slicing, messages and
protected kernel memory, with no input devices or storage.
[docs/OS.md](docs/OS.md) describes it. Several processors work and are
tested, but they share one way into memory, so they only make
register-bound work faster: see [the measurements](#more-processors).

## What is different from the 1980s machines

Each technique in this table was published by others, most of them between
1978 and 2010. [docs/RELATED_WORK.md](docs/RELATED_WORK.md) lists the work
each one follows and what, if anything, is new here.

| Weakness of the originals | cons64 today | State |
|---|---|---|
| Lists scattered through memory, so walking one is a chain of cache misses | The collector copies each list's cells to consecutive addresses (cdr-chasing). L1, L2 and L3 caches sit in front of the heap, and a stride predictor fetches the next cells of a list before the program reaches them | Done, in simulation |
| Odd 36- and 40-bit words to make room for tags | 4 tag bits inside an ordinary 64-bit word, 60-bit payload | Done |
| Microcoded stack machine | Register machine with overlapping fetch and execute; tag checks run in execute | Done |
| One address space, no protection | Still one address space, protected without page tables. Pointers cannot be forged: only `CONS` makes one, arithmetic on a pointer traps, indirect jumps need a code-tagged word. A kernel runs in a secure world with its own registers, code and memory cells; a program handed a pointer to a secure cell can keep it but not open it | Done, in simulation. Programs share one heap and one set of caches |
| Garbage collection pauses the program | The collector is a hardware state machine that runs alongside the program. The processor stops only while its registers are redirected at the start of a collection, however much is live, and a check on every pointer loaded from memory keeps the program away from cells that have not been moved yet. A heap more than three quarters full of live data still gets collections that stop the processor, and so does the `gc` instruction | Done, in simulation. It shortens the waits, not the total: see [the measurements](#collecting-in-the-background) |
| Single processor | One to eight processors (`NCPU`) on one heap, with one collector, one set of caches and one kernel. Each has its own registers in both worlds. An atomic exchange instruction is what locks are built from, and a collection starts only when every processor is between two instructions. The kernel runs programs on all of them from one queue | Done, in simulation. Work that stays in registers runs four times as fast on four processors. Work that allocates gains little, and behind the caches it loses: see [the measurements](#more-processors) |

## Architecture

![cons64 system and hardware architecture](docs/architecture.svg)

- **Tagged words and unforgeable pointers.** Every register and heap word is 64 bits: a 4-bit tag (`[63:60]`) and a 60-bit payload (`[59:0]`). Tag checks run alongside execution in `cons64_core`. Arithmetic accepts only `FIXNUM`s, indirect jumps (`jr`) accept only `CODE`-tagged words, and only `cons` and `scons` produce heap pointers.
- **Two-stage core and two worlds (`rtl/cons64_core.v`).** The synchronous 16K × 32-bit code ROM's output register (`rom_q`) separates fetch from execute, retiring register operations in one cycle when the pipeline is full. The processor runs in either the **secure world** (`ns=0`, code below `seclimit`, `regs[0..15]`) or the **normal world** (`ns=1`, code from `seclimit` up, `regs[16..31]`). Normal-world `svc` calls, faults, and deterministic instruction-count `timer` expirations enter the secure world at `VECTOR` (`0x0001`); `eret` returns via `epc`.
- **Dual hardware checks on secure cells (`rtl/cons64_core.v`, `rtl/cons64_top.v`).** Kernel allocations (`scons`) create `SCONS`-tagged pointers and set a per-cell bit in `sec_map`. Normal-world programs may hold, pass, and compare `SCONS` pointers (used as unforgeable sealed boxes), but dereferencing one is blocked twice independently: by the core's tag check and by the `sec_map` gate in front of the caches.
- **Hardware copying collector with `cdr`-chasing (`rtl/cons64_gc.v`).** The 2<sup>`AW`</sup>-word heap is split into two semispaces with a bump allocator, and a 12-state hardware FSM copies the live cells from one to the other. It normally runs alongside the program: the processor is held only while its 33 roots are redirected (32 more for each further processor), a read barrier in the core hands any old-space pointer the program loads to the collector, and new cells come from the top of the new space until the collection ends. A full collection holds the processor throughout. It is used for the `gc` instruction, for a completely full space, and after a collection that left less than a quarter of a space free. It traces normal-world registers `16..31` first (recording the process's live cell footprint in `ulive` so the kernel can identify and terminate the heaviest process on OOM, cushioned by `reserve`), then secure registers `0..15`, the registers of any other processors, and `kstate`. With `LINEARIZE=1`, the collector chases a copied cell's `cdr` next, packing list spines into consecutive addresses.
- **One to eight processors (`rtl/cons64_top.v`).** `NCPU` cores, each with its own registers, program counter, world, `epc`, `cause` and timer, share the code ROM, the heap and its caches, the collector, and the `kstate`, `seclimit` and `reserve` registers. Core 0 starts at reset and the others when one writes a code address to `boot`. The single memory port serves the cores in turn; the collector goes ahead of them while any core is waiting for it. Two things are kept whole: the two writes that create a cell, and `xchg rd, ra`, which swaps a register with a cell's `car` and is the one atomic instruction. A core that needs a collection waits until every other core has stopped between two instructions. `kick` interrupts the other cores and `wait` puts a core to sleep until it is interrupted. `halt` or a secure-world fault on any core stops all of them. With `NCPU=1` the machine is cycle for cycle what it was before.
- **Three-level cache and stride predictor (`rtl/cons64_memsys.v`, `rtl/cons64_cache.v`, `rtl/cons64_stride.v`).** Three write-back set-associative caches (8-word / 4-cell lines) sit in front of heap RAM and freeze the core, collector, and `rom_q` via `stall` on an L1 miss. The stride predictor tracks 16 PC-indexed `CAR`/`CDR` streams, a unified program `CONS` write stream, and four GC semispace streams, prefetching `PF_DIST` steps ahead into L1 on idle cycles once `cdr`-chasing has linearized lists.
- **Toolchain, Lisp OS, and verification (`os/`, `tools/`, `tb/`).** `tools/lispc.py` compiles bare programs, user processes (`--user`), and the 150-line Lisp kernel (`--kernel`, where every cell and stack frame uses `scons`); `tools/osbuild.py` and `tools/asm.py` link them into one ROM image. Every test and fuzzer run compares cached hardware execution against an ideal one-cycle heap (`CACHE=0`) and the reference interpreter (`tools/lispi.py`) while verifying post-GC heap invariants and zero normal-world secure-cell leaks, and repeats it on two, three and four processors.

Full details are in [docs/ARCHITECTURE.md](docs/ARCHITECTURE.md), [docs/OS.md](docs/OS.md), and [docs/LISP.md](docs/LISP.md).

## Try it

You need Icarus Verilog and Python 3. Verilator is optional, for linting
and for code coverage; cocotb is optional, for the random testbench.

```bash
brew install icarus-verilog
```

```bash
make test
```

This builds each program in `tests/`, simulates it, and checks the result.
After every collection the testbench also verifies that every live pointer
still points at a whole cell in the live heap. Each program runs once with an
ideal one-cycle heap and again behind four different cache configurations,
and the caches are only allowed to change how many cycles it takes. It runs
four more times with the collector set up differently (stopping the
processor for every collection, and collecting without a break), and that
is not allowed to change what the program computes. Last, it runs four
times on machines with two, three and four processors. A program that
starts none of them must not notice. A system under the kernel uses them
all, and there the order of events may change but what each program ends
with may not. The
tests in `tests/os/` are whole systems: the kernel and several programs,
some of them hostile. `make quick` runs everything with one cache
configuration instead of four.

To run one Lisp program and print its value:

```bash
python3 tools/run.py tests/lisp/sort.lisp
```

To run several programs at once under the kernel:

```bash
python3 tools/run.py tests/os/preempt.os
```

To run them on two processors, each program on its own:

```bash
python3 tools/run.py tests/os/preempt.os NCPU=2
```

To compare compiled code against the reference interpreter on 500 random
programs:

```bash
make fuzz
```

To do the same with the programs running as processes under the kernel,
interrupted at random points:

```bash
make fuzz-os
```

To run random programs of single instructions against the reference model,
until the coverage plan is closed (this needs cocotb; see
[verif/README.md](verif/README.md)):

```bash
make cocotb
```

To do that under Verilator and measure how much of the hardware's source
the programs reach:

```bash
make coverage
```

Both compare what they reach with `verif/baseline.json` and fail if
anything has been lost. After a change that is meant to alter coverage,
record a new baseline:

```bash
make baseline
```

To check the Lean 4 proofs, generate SystemVerilog assertions from the proved
models, prove them on the Verilog modules with SymbiYosys and Bitwuzla, and
run the proof-to-RTL link checks (see [formal/README.md](formal/README.md)):

```bash
make formal
```

To measure what the caches and the stride predictor do to a list walk:

```bash
python3 tools/bench_cache.py
```

To compare collecting in the background with stopping the processor:

```bash
python3 tools/bench_gc.py
```

To measure what two and four processors buy:

```bash
python3 tools/bench_smp.py
```

Hardware parameters go after the program name. `CACHE=0` swaps the caches for
an ideal heap that answers every request in one cycle, `PREFETCH=0` turns
the stride predictor off, `CONCURRENT=0` makes the collector stop the
processor for every collection, and `NCPU=4` builds four processors:

```bash
python3 tools/run.py tests/lisp/sort.lisp CACHE=0
```

## An operating system in 150 lines of Lisp

The kernel in [os/kernel.lisp](os/kernel.lisp) is written in the same Lisp
and compiled by the same compiler. It runs in the secure world, where every
cell it makes is one that programs cannot read or write. Programs run in the
normal world and reach the kernel through one instruction.

This system has two programs. The first seals a secret and sends the sealed
box to the second, which tries to open it:

```lisp
;;; program
(let ((box (seal 42)))
  (send 2 box)
  (list 'opened (unseal box)))
;;; program
(defun next () (let ((m (recv))) (if (null m) (progn (yield) (next)) m)))
(car (next))
```

The second program holds a genuine pointer to the cell with 42 in it, and
`car` of that pointer faults in hardware. The kernel ends that program and
the first one finishes: the machine reports `((1 (opened 42)) (2 killed 5))`.

What the hardware adds to make this possible is small: a second set of
registers, one more pointer tag, one bit per heap cell, a timer, and eight
instructions. [docs/OS.md](docs/OS.md) has the system calls and the design.

The same kernel image runs on one processor or several. It keeps one queue
of programs and lets every processor take from it; one lock, taken with the
`xchg` instruction on the way in, keeps them from being in the kernel
together.

## What assembly looks like

The compiler's output is ordinary assembly, and you can write it by hand.
Recursive factorial follows. There is no separate stack: `push` and `pop` are list
operations on the `sp` register, so the collector manages stack memory like
everything else.

```asm
    li   r1, 10
    call fact
    halt

fact:                   ; r1 = n  ->  r1 = n!
    li   r2, 1
    blt  r1, r2, base
    push lr
    push r1
    addi r1, r1, -1
    call fact
    pop  r2
    pop  lr
    mul  r1, r1, r2
    ret
base:
    li   r1, 1
    ret
```

## Measured in simulation

The `linearize` test builds two 20-cell lists whose cells alternate in memory,
then collects once.

| Collector order | List cells directly followed by their successor |
|---|---|
| Plain Cheney (breadth-first) | 0 of 19 |
| cdr-chasing (default) | 19 of 19 |

Collecting those 40 live cells took 442 clock cycles with cdr-chasing and 440
without. Once the pipeline is full, register-only instructions can finish
one per clock. A taken branch or jump adds one cycle to refill the pipeline.
`CAR` and `CDR` reads from the heap and `CONS` take two execute cycles when
collection is unnecessary.

Those counts assume the data is in L1. `tools/bench_cache.py` measures what
happens when it is not. It builds four 500-cell lists whose cells are mixed
together in memory, then walks one of them ten times. The table gives clock
cycles per cell visited, with a 16,384-word heap and the default caches
(L1 64 words, L2 256, L3 1,024; a miss that goes all the way to memory costs
44 cycles).

| Memory layout of the list | Ideal one-cycle heap | Caches | Caches and stride predictor |
|---|---|---|---|
| As built, cells scattered | 8.0 | 52.4 | 52.4 |
| Collected breadth-first (`LINEARIZE=0`), lists alternate cell by cell | 8.0 | 52.9 | 45.6 |
| Collected with cdr-chasing (default), cells consecutive | 8.0 | 11.8 | 8.4 |

A scattered list misses on almost every cell and the predictor cannot help,
because the step from one cell to the next keeps changing. Once the collector
has put the cells in order, four cells share a cache line, and the predictor
turns 1,250 L1 misses into 44.

That table is measured with collections only where the program asks for
them (`CONCURRENT=0`). With the background collector on, a collection
starts by itself near the end of the build, and the list in the first row
is already partly in order when the walk begins: 32.8 cycles per cell with
the caches and 28.8 with the predictor.

### Collecting in the background

`tools/bench_gc.py` runs a program that keeps a table of 800 cells alive
for its whole run while it builds and drops 600 short lists. Every
collection has to move the table. "Longest wait" is the longest unbroken
stretch the processor spent held up by the collector.

| Heap (cells per space) | Memory | Collector stops the processor: cycles | longest wait | Background collector: cycles | longest wait |
|---|---|---|---|---|---|
| 4,096, a fifth live | Ideal | 641,066 | 8,638 | 601,735 | 60 |
| | Caches | 1,149,090 | 72,979 | 1,229,039 | 558 |
| 2,048, two fifths live | Ideal | 719,194 | 8,728 | 635,267 | 64 |
| | Caches | 1,615,426 | 71,483 | 2,077,854 | 614 |
| 1,024, four fifths live | Ideal | 1,333,966 | 8,658 | 1,338,530 | 8,658 |
| | Caches | 5,299,166 | 69,564 | 5,355,023 | 57,830 |

With room in the heap, the longest wait falls from a whole collection to
the time it takes to redirect the registers: about 60 cycles when the cells
involved are in L1, about 600 when they have to come from memory. It no
longer grows with the amount of live data.

The total is another matter. With the ideal heap the background collector
is a little faster, because it works in cycles the program was not using
the memory for. Behind the caches it is 7% and 29% slower in the first two
heaps. The collector moves about one cell per cache miss, the program
creates cells from a line it already holds, and the rule that keeps the
program from outrunning the collector makes it wait, briefly but often.
The last heap is too full for a background collection to be worth
starting, so the collector falls back to stopping the processor and the
two columns come out the same. In heaps of a few dozen cells, where a
collection is mostly the fixed cost of redirecting 33 registers,
collecting in the background costs 20% to 50% more cycles.

These are cycle counts from simulation. Nothing here has been timed on real
hardware. The cache sizes are deliberately small so that a small test heap
overflows them, and the latencies are parameters chosen to resemble the
ratios between real cache levels.

### More processors

![cons64 with several processors: what each owns, what keeps them apart, what they share](docs/multiprocessor.svg)

`tools/bench_smp.py` runs four copies of one program as processes under the
kernel, on hardware with one, two and four processors, and counts the
cycles until the last one ends. "Registers" is a loop that adds numbers and
never touches the heap. "Calls" is `(fib 15)`: the stack is a list, so
every call creates cells. "Lists" builds a list of 100 numbers and adds it
up, 40 times. The time slice is 2,000 instructions.

| Program | Memory | 1 processor | 2 processors | | 4 processors | |
|---|---|---|---|---|---|---|
| Registers | Ideal | 703,791 | 350,093 | 2.01x | 175,647 | 4.01x |
| | Caches | 961,964 | 496,390 | 1.94x | 282,718 | 3.40x |
| Calls | Ideal | 297,998 | 229,929 | 1.30x | 221,797 | 1.34x |
| | Caches | 1,009,761 | 1,106,487 | 0.91x | 1,304,164 | 0.77x |
| Lists | Ideal | 688,547 | 521,055 | 1.32x | 503,554 | 1.37x |
| | Caches | 2,147,866 | 2,333,039 | 0.92x | 2,873,154 | 0.75x |

Work that stays in registers scales with the number of processors. Work
that allocates does not, and behind the caches four processors finish
later than one. Three things are shared, and each costs:

- **One way into memory.** A program that creates a cell on every call
  wants the memory port most of the time, and the port serves one processor
  per cycle. With the ideal heap that caps the gain at about a third.
- **One set of caches.** Four programs take turns allocating, so their
  cells are interleaved in the heap and a list no longer sits in
  consecutive words. Their lines push each other out of the eight-line L1,
  and while a miss is being fetched nobody else is served either.
- **One collector.** It copies one word at a time however many processors
  are creating garbage, and every collection starts by redirecting 32
  registers for each of them.

With a time slice of 200 instructions, which is less than the kernel
spends on one switch, the kernel's lock joins the list: only one processor
can be in the kernel at a time. There four processors are 1.9 times
faster on the register loop with the ideal heap (1.7 behind the caches),
and 1.25 to 1.7 times faster on the other two.

So this is the machinery for several processors, correct and tested, with
the bottlenecks still in place. Item 9 of the roadmap is what would remove
them.

## Layout

| Path | Contents |
|---|---|
| `rtl/cons64_core.v` | Two-stage processor pipeline, both worlds' registers, tag and privilege checks, the read barrier |
| `rtl/cons64_gc.v` | Allocator and copying collector, background and stop-the-processor |
| `rtl/cons64_memsys.v` | Heap RAM, with L1, L2 and L3 in front of it when `CACHE=1` |
| `rtl/cons64_cache.v` | One cache level: set-associative, write-back |
| `rtl/cons64_stride.v` | Stride predictor that tells L1 what to fetch next |
| `rtl/cons64_top.v` | The cores, collector, heap memory system and code ROM wired together; who gets the memory port; how a collection is started with several cores; the secure-cell check at the memory |
| `os/kernel.lisp`, `os/user.lisp` | The kernel, and the functions programs call it with |
| `tb/tb.v` | Testbench and heap invariant checker |
| `tools/lispc.py` | Lisp compiler |
| `tools/lispi.py` | Reference interpreter, used to check the compiler |
| `tools/asm.py` | Assembler |
| `tools/run.py` | Run one program |
| `tools/osbuild.py` | Links the kernel and some programs into one image |
| `tools/run_tests.py`, `tools/fuzz.py` | Test runner and random-program fuzzer |
| `tools/fuzz_os.py` | The fuzzer again, with the programs as processes under the kernel |
| `tools/bench_cache.py` | List-walk measurement across memory layouts and cache settings |
| `tools/bench_gc.py` | Background collection against stopping the processor, across heap sizes |
| `tools/bench_smp.py` | The same programs on one, two and four processors |
| `verif/` | The cocotb testbench: reference model, random program generator, coverage plan, and a check that it notices broken designs |
| `layout/` | The smallest whole machine placed and routed in SKY130: configuration, pictures of the layout, and a viewer that shows it layer by layer |
| `formal/` | Compositional formal verification (AssertALL): Lean 4 specifications, models, refinement and bridge proofs, generated SVAs, SymbiYosys tasks, and link safeguards |
| `tests/`, `tests/lisp/`, `tests/os/` | Assembly programs, Lisp programs and whole systems, with their expected results |
| `docs/ARCHITECTURE.md` | Word format, instruction set, collector algorithm, caches, the two worlds, several processors |
| `docs/architecture.svg` | Full hardware, memory hierarchy, dual-world and toolchain architecture diagram |
| `docs/multiprocessor.svg` | Several processors: what each one owns, the logic between them, and what they share |
| `docs/OS.md` | The kernel: system calls, sealed boxes, scheduling, limits |
| `docs/LISP.md` | The Lisp dialect and how it is compiled |
| `docs/RELATED_WORK.md` | Published work each part follows, with DOIs, and which combinations turned up no prior paper |

## Roadmap

1. Synthesize for a low-cost FPGA with the open-source Yosys toolchain and
   report real area and clock speed.
2. Grow the Lisp: closures, global variables, division, strings, and a
   compiler written in Lisp instead of Python.
3. Make background collection cheaper behind the caches: copy without
   fetching the destination line, and let the collector's misses overlap
   with the program's instead of taking turns at one port.
4. Allocate without fetching: `CONS` into a fresh cache line currently reads
   the old contents of that line from memory first, only to overwrite them.
5. Redirect the registers a few at a time, and collect short-lived cells
   separately from long-lived ones, so that a crowded heap no longer falls
   back to stopping the processor.
6. Vectors, strings and wider integers; arithmetic overflow currently wraps.
7. Give the kernel more to manage: console input and interrupts from
   devices, a receive that waits, programs loaded after start-up.
8. Save a program's registers without allocating: a context switch costs 274
   instructions today, most of them building and taking apart a list.
9. Make more processors worth having for programs that allocate: give each
   processor its own first-level cache and its own stretch of the heap to
   allocate from, so that they stop taking turns at one port and stop
   scattering each other's lists. Then let more than one processor into
   the kernel at a time.
10. Bound the wait for memory with several processors. Under random
    testing one `cons` waited 20,341 cycles through one collection after
    another while a second processor kept allocating. Formal specification
    of `cons64_top` and `cons64_gc` identified the mechanism (freed cells
    are not reserved for cores coming out of `S_GCIDLE`, and `GC_EAGER`
    re-asserts `gc_want` before the waiting core wins `rr`; see
    [formal/README.md](formal/README.md)); the hardware change to bound the
    wait is still open.
11. Close the gaps the random testbench leaves: programs in which
    processors share cells. The rules in `rtl/cons64_top.v` now have a
    machine-checked Lean 4 specification and bounded SymbiYosys proof in
    `formal/`.

## Lineage

- Steele and Sussman, *Design of LISP-based Processors* (MIT AI Memo 514, 1979),
  and the SCHEME-79 chip.
- The MIT CADR and Symbolics 3600 for tagged architecture.
- C. J. Cheney, *A Nonrecursive List Compacting Algorithm* (1970), the basis of
  the collector.
- Henry Baker, *List Processing in Real Time on a Serial Computer* (1978), for
  collecting while the program runs: the read barrier, and tying the
  collector's progress to allocation.
- David Moon, *Garbage Collection in a Large Lisp System* (1984), for the idea
  that copy order should follow list structure.

[docs/RELATED_WORK.md](docs/RELATED_WORK.md) has the fuller comparison with
later work, including hardware collectors from 1994 to 2024.

## License

MIT. See [LICENSE](LICENSE).
