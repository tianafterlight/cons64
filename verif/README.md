# The cocotb testbench

Random programs, one instruction at a time, against a reference model, until
a written coverage plan is closed. What it checks and what it found is in
[docs/ARCHITECTURE.md](../docs/ARCHITECTURE.md#random-instructions-against-a-model);
this page is how to use it.

## Setting up

Icarus Verilog, Python 3, and cocotb 2:

```bash
python3 -m venv .venv
```

```bash
.venv/bin/pip install -r verif/requirements.txt
```

The Makefile uses `.venv/bin/python` if it is there and `python3` otherwise.

## Running

```bash
make cocotb
```

2,050 programs on 19 configurations, a little over two minutes on ten
cores. It fails if the hardware and the model disagree anywhere, if a
coverage bin was not reached, if a waiver was not needed, if something
happened that the plan does not list, or if coverage has gone down since
the baseline was recorded. `make cocotb-quick` runs a tenth of it and only
fails on a disagreement.

```bash
make coverage
```

The same under Verilator, with line, branch, condition and toggle coverage
of the hardware printed at the end and compared with the baseline as well.
Verilator cannot build in a path that
contains a space; if the repository's does, the build goes to the
temporary folder, and the Python environment must not be in such a path
either.

`verif/run.py` takes options for everything else:

| Option | |
|---|---|
| `--config NAME ...` | only these configurations (`--list` shows them) |
| `--seeds N` | N programs for each share of a configuration (default 50) |
| `--seed N` | the first seed |
| `--asm FILE` | run this assembly file against the model instead of random programs |
| `--rtl DIR` | test the hardware in this folder |
| `--sim verilator`, `--code-coverage` | as `make coverage` |
| `--closed` | fail on coverage holes even in a partial run |
| `--baseline FILE` | compare with this file instead of `verif/baseline.json` |
| `--update-baseline` | record this run as the baseline (a whole run that passes) |

## What coverage is counted

The plan in `cover.py` has two levels, and every bin belongs to one
column of the table a run prints:

```
bins hit / planned, by instruction and by part of the machine
(ISA: the instruction set; the rest are the modules in rtl/)

                 ISA       core         gc     memsys     stride        top         all
halt             2/2        2/2        2/2          -          -        2/2         8/8
...
cons           17/17        5/5        5/5        9/9        8/8      14/14       58/58
car            28/28        3/3        3/3        5/5        5/5        6/6       50/50
...
xchg           32/32        4/4        4/4        9/9        9/9        8/8       66/66
illegal          4/4        1/1        2/2          -          -        2/2         9/9
(none)       128/128    131/131      52/52      26/27          -      26/26     363/364
all          786/786    191/191    130/130      73/74      43/43    141/141   1364/1365
```

`ISA` is what the instruction set promises: opcode values, register
fields, worlds, faults, operand tags. The other columns are an instruction
crossed with something that module does: the processor states it passes
through, what the collector is doing meanwhile, which cache level answers
its heap access, what the stride predictor makes of that access, and what
it meets at the shared heap port. `(none)` is the bins that belong to no
single instruction. The same table and every bin with its count are
written to `verif/coverage.txt`. What the bins are is in
[docs/ARCHITECTURE.md](../docs/ARCHITECTURE.md#random-instructions-against-a-model).

## The baseline

`verif/baseline.json` holds how often each bin was reached by the run it
was recorded from and, per file of the hardware, the code coverage
Verilator measured. A whole run (no `--config`, `--seeds` or `--asm`) is
compared with it:

| | |
|---|---|
| a bin the baseline reached is not reached | the run fails |
| a file's line, branch or condition coverage is lower (`make coverage` only) | the run fails |
| a bin is reached less than a quarter as often (of those reached 20 times or more) | reported |
| bins are reached that the baseline does not have | reported |

This is a design whose stride predictor was made never to fire. Every
program still gets the right answer:

```
against the baseline (verif/baseline.json, 2050 programs): 19 lost
    lost: cache / prefetch issued  (reached 533 times before)
    lost: cache / prefetch used  (reached 502 times before)
    lost: access served from / car from a prefetched line  (reached 599 times before)
    ...
    lost: access and predictor / scons cdr fires a prefetch  (reached 5261 times before)

FAILED: the coverage plan is not closed
```

A lost bin that the plan still lists is also a hole, as here. If the plan
is closed and something the baseline has is gone (a bin taken out of the
plan, or code coverage down), the last line is `FAILED: coverage has gone
down since the baseline was recorded`. A drop in code coverage reads
`lost: cons64_stride.v branch coverage  (93.3%, was 100.0%)`.
`verif/mutants.py --coverage` runs this design and one other of the kind.

If the loss is meant, say because a feature was removed or the generator
changed:

```bash
make baseline
```

That runs under Verilator, so the file gets both the bins and the code
coverage, and the change to it is part of the commit. Recording under
Icarus (`verif/run.py --update-baseline`) updates the bins and keeps the
code coverage that was there.

## When it fails

This is a design in which `blt` was made to compare unsigned:

```
eager seed 300002: cycle 960: cpu0 pc: hardware 297, model 299
    again: verif/run.py --sim icarus --config eager --seed 300002 --seeds 1
```

The program that failed is written to `verif/failures/` as assembly, with a
log of the last events before the disagreement next to it. The `again`
line runs that one program. A seed gives the same program every time.

Setting `C64_WATCH=4000` prints what every processor and the collector are
doing each time a processor has completed nothing for that many cycles.

## The files

| File | |
|---|---|
| `model.py` | The reference model: the instruction set with no pipeline, memory port, caches or collector |
| `gen.py` | The program generator |
| `cover.py` | The coverage plan, and the bookkeeping for it |
| `waivers.py` | Bins that cannot be reached, each with its reason |
| `test_cons64.py` | The cocotb test: runs model and hardware side by side and compares |
| `run.py` | Builds the configurations, runs them in parallel, adds up coverage, compares with the baseline |
| `baseline.json` | The coverage every whole run is compared with |
| `mutants.py` | Breaks the hardware in one place at a time and checks that the bench notices; with `--coverage`, the changes that only lower coverage |

## Adding to the plan

A new bin goes into `plan()` in `cover.py` and a `hit()` call where the
testbench can see it happen. A new group also needs its column in
`LEVEL_OF`, and a place in `BY_OPCODE` if its bins start with the name of
an instruction. Then `make baseline`, so that the new bins are held from
now on. If nothing reaches it, either the generator
needs to learn to (most of `gen.py` is that), or it cannot happen, and
then it belongs in `waivers.py` with the line of hardware that says why.
A waived bin that is reached fails the run, so a waiver cannot outlive its
reason.
