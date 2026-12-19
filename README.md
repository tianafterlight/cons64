# cons64

A small Lisp processor in Verilog: 64-bit tagged words, cons-cell memory, and a
garbage collector built into the hardware.

It is a new design in the tradition of the MIT CADR, SCHEME-79 and the Symbolics
machines. It reuses none of their code. The goal is to keep what made those
machines elegant, and to fix the things that have aged badly.

## Status

**Early, simulation only.** The design passes its test suite in Icarus Verilog
and is clean under `verilator --lint-only -Wall`. It has not been synthesized or
run on an FPGA, and there is no Lisp compiler yet: programs are written in
assembly.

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

This assembles each program in `tests/`, simulates it, and checks the result.
After every collection the testbench also verifies that every live pointer
still points at a whole cell in the live heap.

## What a program looks like

Recursive factorial. There is no separate stack: `push` and `pop` are list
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
| `tools/asm.py` | Assembler |
| `tools/run_tests.py` | Test runner |
| `tests/` | Test programs with their expected results |
| `docs/ARCHITECTURE.md` | Word format, instruction set, collector algorithm |

## Roadmap

1. Synthesize for a low-cost FPGA with the open-source Yosys toolchain and
   report real area and clock speed.
2. A compiler from a small Lisp subset, so tests are written in Lisp.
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
