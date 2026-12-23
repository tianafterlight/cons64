.PHONY: test quick fuzz fuzz-os lint clean

test:
	python3 tools/run_tests.py

# Random Lisp programs: compiled code on the simulator against the interpreter.
fuzz:
	python3 tools/fuzz.py 500 1

# The same, three at a time as processes under the kernel.
fuzz-os:
	python3 tools/fuzz_os.py 100 1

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
	rm -rf build
