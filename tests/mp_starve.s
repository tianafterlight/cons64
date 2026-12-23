; Three processors do nothing but read one cell, as fast as they can, and
; keep the memory busy. The fourth makes 3000 cells of garbage in a heap of
; 128, which takes many collections. The collector is otherwise served only
; in cycles that no processor wants, and here those are few; so when a
; processor is waiting for the collector, the collector goes first. Without
; that rule this run takes about 49,000 cycles.
; param: NCPU=4
; param: AW=8
; expect: halt
; expect: r1 fixnum 3000
; expect: gc >= 10
; expect: cycles <= 45000
    li   r1, 42
    cons r2, r1, r0
    mts  kstate, r2            ; the cell the others read
    lcode r3, reader
    mts  boot, r3
    li   r1, 0
    li   r4, 3000
    li   r5, 0
work:
    cons r6, r4, r0            ; garbage
    addi r1, r1, 1
    addi r4, r4, -1
    bne  r4, r5, work
    mov  r6, r0
    halt
reader:
    mfs  r2, kstate
again:
    car  r3, r2
    car  r3, r2
    car  r3, r2
    car  r3, r2
    car  r3, r2
    car  r3, r2
    car  r3, r2
    car  r3, r2
    jmp  again
