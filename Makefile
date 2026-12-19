.PHONY: test lint clean

test:
	python3 tools/run_tests.py

lint:
	verilator --lint-only -Wall -Irtl --top-module cons64_top rtl/cons64_top.v rtl/cons64_core.v rtl/cons64_gc.v

clean:
	rm -rf build
