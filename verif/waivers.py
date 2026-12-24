"""Bins of the coverage plan that are not expected to be hit, each with the
reason. run.py fails if a waived bin is hit after all: the reason is then
wrong and the waiver has to go.
"""
WAIVED = {
    ("cache state", "L1 ALLOC"):
        "an entry is claimed without reading it only for a write of a whole line; "
        "L1 is written one word at a time, by the processor (cons64_memsys.v, u_wmask)",
}
