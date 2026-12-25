.PHONY: test quick fuzz fuzz-os cocotb cocotb-quick coverage baseline formal formal-mutants lint clean \
        layout layout-check layout-pictures

# The cocotb testbench needs cocotb; a virtual environment in .venv is used
# if there is one (python3 -m venv .venv && .venv/bin/pip install -r verif/requirements.txt).
COCOTB_PYTHON ?= $(if $(wildcard .venv/bin/python),.venv/bin/python,python3)

test:
	python3 tools/run_tests.py

# Random Lisp programs: compiled code on the simulator against the interpreter.
fuzz:
	python3 tools/fuzz.py 500 1

# The same, three at a time as processes under the kernel.
fuzz-os:
	python3 tools/fuzz_os.py 100 1

# Random programs at the instruction level, against a reference model, until
# the coverage plan is closed, and no bin that verif/baseline.json has is
# missing. See verif/README.md.
cocotb:
	$(COCOTB_PYTHON) verif/run.py

# A tenth of that. Coverage will not close; mismatches still fail.
cocotb-quick:
	$(COCOTB_PYTHON) verif/run.py --seeds 5

# The same with Verilator, which also measures line, branch, condition and
# toggle coverage of the hardware, and compares that with the baseline too.
coverage:
	$(COCOTB_PYTHON) verif/run.py --sim verilator --code-coverage

# Record what `make coverage` reaches as the new baseline. Only after a
# change that is meant to alter coverage; the difference shows in git.
baseline:
	$(COCOTB_PYTHON) verif/run.py --sim verilator --code-coverage --update-baseline

# Compositional formal verification (AssertALL): Lean 4 proofs + mechanical
# SVA generation + SymbiYosys model checking + link safeguards. See formal/README.md.
formal:
	python3 formal/run_formal.py

formal-mutants:
	python3 formal/run_formal.py --skip-tv --module cons64_stride --mutants

# A shorter test run: one cache configuration instead of four.
quick:
	CONS64_QUICK=1 python3 tools/run_tests.py

lint:
	verilator --lint-only -Wall -Irtl --top-module cons64_top rtl/cons64_top.v rtl/cons64_core.v rtl/cons64_gc.v \
		rtl/cons64_memsys.v rtl/cons64_cache.v rtl/cons64_stride.v
	verilator --lint-only -Wall -Irtl -GCACHE=0 --top-module cons64_top rtl/cons64_top.v \
		rtl/cons64_core.v rtl/cons64_gc.v rtl/cons64_memsys.v rtl/cons64_cache.v rtl/cons64_stride.v
	verilator --lint-only -Wall -Irtl -GCONCURRENT=0 --top-module cons64_top rtl/cons64_top.v \
		rtl/cons64_core.v rtl/cons64_gc.v rtl/cons64_memsys.v rtl/cons64_cache.v rtl/cons64_stride.v
	verilator --lint-only -Wall -Irtl -GNCPU=2 --top-module cons64_top rtl/cons64_top.v \
		rtl/cons64_core.v rtl/cons64_gc.v rtl/cons64_memsys.v rtl/cons64_cache.v rtl/cons64_stride.v
	verilator --lint-only -Wall -Irtl -GNCPU=4 -GCACHE=0 --top-module cons64_top rtl/cons64_top.v \
		rtl/cons64_core.v rtl/cons64_gc.v rtl/cons64_memsys.v rtl/cons64_cache.v rtl/cons64_stride.v

# The smallest whole machine placed and routed in SKY130, with LibreLane in
# its container. See layout/README.md. The kit is the one `ciel` downloads.
LIBRELANE_IMAGE ?= ghcr.io/librelane/librelane:2.4.13
PDK_ROOT ?= $(HOME)/.ciel
LAYOUT_RUN = docker run --rm -v "$(CURDIR):/work" -v "$(PDK_ROOT):/pdk" -w /work/layout \
	$(LIBRELANE_IMAGE)
LAYOUT_CELLS = /pdk/sky130A/libs.ref/sky130_fd_sc_hd/verilog

# About half an hour. Leaves the GDS in layout/runs/full/final/gds.
layout:
	$(LAYOUT_RUN) librelane --pdk-root /pdk --run-tag full --overwrite config.json

# The ROM's program on the Verilog source, then on the routed netlist of
# SKY130 cells: the two RESULT lines must be the same.
layout-check:
	$(LAYOUT_RUN) sh -c 'iverilog -g2012 -I../rtl -o /tmp/rtl.vvp tb_chip.v cons64_chip.v \
		../rtl/cons64_top.v ../rtl/cons64_core.v ../rtl/cons64_gc.v ../rtl/cons64_memsys.v \
		../rtl/cons64_cache.v ../rtl/cons64_stride.v && vvp -n /tmp/rtl.vvp | grep -E "OUT|RESULT" && \
		iverilog -g2012 -DFUNCTIONAL -DUNIT_DELAY=\#1 -o /tmp/gl.vvp tb_chip.v \
		$(LAYOUT_CELLS)/primitives.v $(LAYOUT_CELLS)/sky130_fd_sc_hd.v \
		runs/full/final/nl/cons64_chip.nl.v && vvp -n /tmp/gl.vvp | grep -E "OUT|RESULT"'

# The pictures in layout/images and the layers layout/viewer/index.html shows.
layout-pictures:
	$(LAYOUT_RUN) klayout -zz -r render.py -rd run=runs/full -rd pdk=/pdk/sky130A -rd out=.

clean:
	rm -rf build sim_build verif/failures verif/coverage.txt formal/build
