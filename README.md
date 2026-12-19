# cons64

A small Lisp processor in Verilog: 64-bit tagged words, cons-cell memory, and a
garbage collector built into the hardware. It comes with a compiler for a small
Lisp, so you can write programs like this and run them on the simulated chip:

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
run on an FPGA. The Lisp is a small subset with no closures, strings or
division yet; [docs/LISP.md](docs/LISP.md) lists what is and is not there.

## What is different from the 1980s machines

| Weakness of the originals | cons64 today | State |
|---|---|---|
| Lists scattered through memory, so walking one is a chain of cache misses | The collector copies each list's cells to consecutive addresses (cdr-chasing) | Done |
| Odd 36- and 40-bit words to make room for tags | 4 tag bits inside an ordinary 64-bit word, 60-bit payload | Done |
| Microcoded stack machine | Register machine with overlapping fetch and execute; tag checks run in execute | Done |
| One address space, no protection | Pointers cannot be forged: only `CONS` makes one, arithmetic on a pointer traps, indirect jumps need a code-tagged word | Partly: memory safety, no isolation between programs yet |
| Garbage collection pauses the program | Collection is a hardware state machine, but it still stops the processor while it runs | Not yet |
| Single processor | Single processor | Not started |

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
still points at a whole cell in the live heap.

To run one Lisp program and print its value:

```bash
python3 tools/run.py tests/lisp/sort.lisp
```

To compare compiled code against the reference interpreter on 500 random
programs:

```bash
make fuzz
```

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

These are cycle counts from simulation. Nothing here has been timed on real
hardware, and the benefit of contiguous lists depends on a cache that this
design does not have yet.

## Layout

| Path | Contents |
|---|---|
| `rtl/cons64_core.v` | Two-stage processor pipeline, register file and tag checks |
| `rtl/cons64_gc.v` | Allocator and copying collector |
| `rtl/cons64_top.v` | Core, collector, heap RAM and code ROM wired together |
| `tb/tb.v` | Testbench and heap invariant checker |
| `tools/lispc.py` | Lisp compiler |
| `tools/lispi.py` | Reference interpreter, used to check the compiler |
| `tools/asm.py` | Assembler |
| `tools/run.py` | Run one program |
| `tools/run_tests.py`, `tools/fuzz.py` | Test runner and random-program fuzzer |
| `tests/`, `tests/lisp/` | Assembly and Lisp test programs with their expected results |
| `docs/ARCHITECTURE.md` | Word format, instruction set, collector algorithm |
| `docs/LISP.md` | The Lisp dialect and how it is compiled |

## Roadmap

1. Synthesize for a low-cost FPGA with the open-source Yosys toolchain and
   report real area and clock speed.
2. Grow the Lisp: closures, global variables, division, strings, and a
   compiler written in Lisp instead of Python.
3. Incremental collection with a hardware read barrier (Baker's algorithm), so
   the program keeps running during a collection.
4. Add a cache in front of the heap to measure the effect of contiguous lists.
5. Vectors, strings and wider integers; arithmetic overflow currently wraps.
6. Isolation between programs, building on the unforgeable pointers.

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
