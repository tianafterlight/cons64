.PHONY: test fuzz lint clean

test:
	python3 tools/run_tests.py

# Random Lisp programs: compiled code on the simulator against the interpreter.
fuzz:
	python3 tools/fuzz.py 500 1

lint:
	verilator --lint-only -Wall -Irtl --top-module cons64_top rtl/cons64_top.v rtl/cons64_core.v rtl/cons64_gc.v

clean:
	rm -rf build
