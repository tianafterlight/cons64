.PHONY: test fuzz lint clean

test:
	python3 tools/run_tests.py

# Random Lisp programs: compiled code on the simulator against the interpreter.
fuzz:
	python3 tools/fuzz.py 500 1

lint:
	verilator --lint-only -Wall -Irtl --top-module cons64_top rtl/cons64_top.v rtl/cons64_core.v rtl/cons64_gc.v \
		rtl/cons64_memsys.v rtl/cons64_cache.v rtl/cons64_stride.v
	verilator --lint-only -Wall -Irtl -GCACHE=0 --top-module cons64_top rtl/cons64_top.v \
		rtl/cons64_core.v rtl/cons64_gc.v rtl/cons64_memsys.v rtl/cons64_cache.v rtl/cons64_stride.v

clean:
	rm -rf build
