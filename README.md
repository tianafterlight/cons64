# cons64

A small Lisp processor in Verilog: 64-bit tagged words, cons-cell memory, a
garbage collector built into the hardware, a three-level cache with a
stride predictor in front of the heap, and a secure world that a small
operating system kernel runs in. It comes with a compiler for a small Lisp,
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
and is clean under `verilator --lint-only -Wall`. It has not been synthesized or
run on an FPGA. The cache latencies are model parameters, not measurements of
real memory. The Lisp is a small subset with no closures, strings or
division yet; [docs/LISP.md](docs/LISP.md) lists what is and is not there.
The kernel is small too: several programs, time slicing, messages and
protected kernel memory, with no input devices or storage.
[docs/OS.md](docs/OS.md) describes it.

## What is different from the 1980s machines

| Weakness of the originals | cons64 today | State |
|---|---|---|
| Lists scattered through memory, so walking one is a chain of cache misses | The collector copies each list's cells to consecutive addresses (cdr-chasing). L1, L2 and L3 caches sit in front of the heap, and a stride predictor fetches the next cells of a list before the program reaches them | Done, in simulation |
| Odd 36- and 40-bit words to make room for tags | 4 tag bits inside an ordinary 64-bit word, 60-bit payload | Done |
| Microcoded stack machine | Register machine with overlapping fetch and execute; tag checks run in execute | Done |
| One address space, no protection | Still one address space, protected without page tables. Pointers cannot be forged: only `CONS` makes one, arithmetic on a pointer traps, indirect jumps need a code-tagged word. A kernel runs in a secure world with its own registers, code and memory cells; a program handed a pointer to a secure cell can keep it but not open it | Done, in simulation. Programs share one heap and one set of caches |
| Garbage collection pauses the program | Collection is a hardware state machine, but it still stops the processor while it runs | Not yet |
| Single processor | Single processor | Not started |

## Architecture

![cons64 system and hardware architecture](docs/architecture.svg)

- **Tagged words and unforgeable pointers.** Every register and heap word is 64 bits: a 4-bit tag (`[63:60]`) and a 60-bit payload (`[59:0]`). Tag checks run alongside execution in `cons64_core`. Arithmetic accepts only `FIXNUM`s, indirect jumps (`jr`) accept only `CODE`-tagged words, and only `cons` and `scons` produce heap pointers.
- **Two-stage core and two worlds (`rtl/cons64_core.v`).** The synchronous 16K × 32-bit code ROM's output register (`rom_q`) separates fetch from execute, retiring register operations in one cycle when the pipeline is full. The processor runs in either the **secure world** (`ns=0`, code below `seclimit`, `regs[0..15]`) or the **normal world** (`ns=1`, code from `seclimit` up, `regs[16..31]`). Normal-world `svc` calls, faults, and deterministic instruction-count `timer` expirations enter the secure world at `VECTOR` (`0x0001`); `eret` returns via `epc`.
- **Dual hardware checks on secure cells (`rtl/cons64_core.v`, `rtl/cons64_top.v`).** Kernel allocations (`scons`) create `SCONS`-tagged pointers and set a per-cell bit in `sec_map`. Normal-world programs may hold, pass, and compare `SCONS` pointers (used as unforgeable sealed boxes), but dereferencing one is blocked twice independently: by the core's tag check and by the `sec_map` gate in front of the caches.
- **Hardware copying collector with `cdr`-chasing (`rtl/cons64_gc.v`).** The 2<sup>`AW`</sup>-word heap is split into two semispaces with a bump allocator. On collection, a 12-state hardware FSM traces normal-world registers `16..31` first (recording the process's live cell footprint in `ulive` so the kernel can identify and terminate the heaviest process on OOM, cushioned by `reserve`), then traces secure registers `0..15` and `kstate`. With `LINEARIZE=1`, copying a cell immediately chases its `cdr`, packing list spines into consecutive addresses.
- **Three-level cache and stride predictor (`rtl/cons64_memsys.v`, `rtl/cons64_cache.v`, `rtl/cons64_stride.v`).** Three write-back set-associative caches (8-word / 4-cell lines) sit in front of heap RAM and freeze the core, collector, and `rom_q` via `stall` on an L1 miss. The stride predictor tracks 16 PC-indexed `CAR`/`CDR` streams, a unified program `CONS` write stream, and four GC semispace streams, prefetching `PF_DIST` steps ahead into L1 on idle cycles once `cdr`-chasing has linearized lists.
- **Toolchain, Lisp OS, and verification (`os/`, `tools/`, `tb/`).** `tools/lispc.py` compiles bare programs, user processes (`--user`), and the 111-line Lisp kernel (`--kernel`, where every cell and stack frame uses `scons`); `tools/osbuild.py` and `tools/asm.py` link them into one ROM image. Every test and fuzzer run compares cached hardware execution against an ideal one-cycle heap (`CACHE=0`) and the reference interpreter (`tools/lispi.py`) while verifying post-GC heap invariants and zero normal-world secure-cell leaks.

Full details are in [docs/ARCHITECTURE.md](docs/ARCHITECTURE.md), [docs/OS.md](docs/OS.md), and [docs/LISP.md](docs/LISP.md).

## Try it

You need Icarus Verilog and Python 3. Verilator is optional, for linting.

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
and the caches are only allowed to change how many cycles it takes. The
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

To measure what the caches and the stride predictor do to a list walk:

```bash
python3 tools/bench_cache.py
```

Hardware parameters go after the program name. `CACHE=0` swaps the caches for
an ideal heap that answers every request in one cycle, and `PREFETCH=0` turns
the stride predictor off:

```bash
python3 tools/run.py tests/lisp/sort.lisp CACHE=0
```

## An operating system in 110 lines of Lisp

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

Collecting those 40 live cells took 611 clock cycles with cdr-chasing and 571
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

These are cycle counts from simulation. Nothing here has been timed on real
hardware. The cache sizes are deliberately small so that a small test heap
overflows them, and the latencies are parameters chosen to resemble the
ratios between real cache levels.

## Layout

| Path | Contents |
|---|---|
| `rtl/cons64_core.v` | Two-stage processor pipeline, both worlds' registers, tag and privilege checks |
| `rtl/cons64_gc.v` | Allocator and copying collector |
| `rtl/cons64_memsys.v` | Heap RAM, with L1, L2 and L3 in front of it when `CACHE=1` |
| `rtl/cons64_cache.v` | One cache level: set-associative, write-back |
| `rtl/cons64_stride.v` | Stride predictor that tells L1 what to fetch next |
| `rtl/cons64_top.v` | Core, collector, heap memory system and code ROM wired together; the secure-cell check at the memory |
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
| `tests/`, `tests/lisp/`, `tests/os/` | Assembly programs, Lisp programs and whole systems, with their expected results |
| `docs/ARCHITECTURE.md` | Word format, instruction set, collector algorithm, caches, the two worlds |
| `docs/architecture.svg` | Full hardware, memory hierarchy, dual-world and toolchain architecture diagram |
| `docs/OS.md` | The kernel: system calls, sealed boxes, scheduling, limits |
| `docs/LISP.md` | The Lisp dialect and how it is compiled |

## Roadmap

1. Synthesize for a low-cost FPGA with the open-source Yosys toolchain and
   report real area and clock speed.
2. Grow the Lisp: closures, global variables, division, strings, and a
   compiler written in Lisp instead of Python.
3. Incremental collection with a hardware read barrier (Baker's algorithm), so
   the program keeps running during a collection.
4. Allocate without fetching: `CONS` into a fresh cache line currently reads
   the old contents of that line from memory first, only to overwrite them.
5. Vectors, strings and wider integers; arithmetic overflow currently wraps.
6. Give the kernel more to manage: console input and interrupts from
   devices, a receive that waits, programs loaded after start-up.
7. Save a program's registers without allocating: a context switch costs 243
   instructions today, most of them building and taking apart a list.

## Lineage

- Steele and Sussman, *Design of LISP-based Processors* (MIT AI Memo 514, 1979),
  and the SCHEME-79 chip.
- The MIT CADR and Symbolics 3600 for tagged architecture.
- C. J. Cheney, *A Nonrecursive List Compacting Algorithm* (1970), the basis of
  the collector.
- David Moon, *Garbage Collection in a Large Lisp System* (1984), for the idea
  that copy order should follow list structure.

## License

MIT. See [LICENSE](LICENSE).
