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

1,850 programs on 16 configurations, about two minutes on ten cores. It
fails if the hardware and the model disagree anywhere, if a coverage bin
was not reached, if a waiver was not needed, or if something happened that
the plan does not list. `make cocotb-quick` runs a tenth of it and only
fails on a disagreement.

```bash
make coverage
```

The same under Verilator, with line, branch, condition and toggle coverage
of the hardware printed at the end. Verilator cannot build in a path that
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
| `run.py` | Builds the configurations, runs them in parallel, adds up coverage |
| `mutants.py` | Breaks the hardware in one place at a time and checks that the bench notices |

## Adding to the plan

A new bin goes into `plan()` in `cover.py` and a `hit()` call where the
testbench can see it happen. If nothing reaches it, either the generator
needs to learn to (most of `gen.py` is that), or it cannot happen, and
then it belongs in `waivers.py` with the line of hardware that says why.
A waived bin that is reached fails the run, so a waiver cannot outlive its
reason.
