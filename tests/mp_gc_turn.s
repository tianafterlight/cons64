; Processor 0 executes forty GC instructions in a row. Processor 1 executes
; one and halts the machine. Each time a collection ends both are asking
; for the next, in the same cycle. They have to get theirs in turn: when
; the lower-numbered processor always won, processor 1 got nowhere until
; processor 0 had finished all forty: 41 collections instead of 2.
; param: NCPU=2
; param: AW=8
; expect: halt
; expect: gc <= 4
    li   r1, 7
    cons r2, r1, r0            ; something for the collector to copy
    lcode r3, other
    mts  boot, r3
    gc
    gc
    gc
    gc
    gc
    gc
    gc
    gc
    gc
    gc
    gc
    gc
    gc
    gc
    gc
    gc
    gc
    gc
    gc
    gc
    gc
    gc
    gc
    gc
    gc
    gc
    gc
    gc
    gc
    gc
    gc
    gc
    gc
    gc
    gc
    gc
    gc
    gc
    gc
    gc
    halt
other:
    gc
    halt
