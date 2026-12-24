.PHONY: test quick fuzz fuzz-os cocotb cocotb-quick coverage baseline lint clean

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

clean:
	rm -rf build sim_build verif/failures verif/coverage.txt
