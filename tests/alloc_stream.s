; Allocation from four different CONS instructions, two of which run only in
; some rounds. No single instruction sees a steady step from one of its
; allocations to its next, but all heap writes together follow the allocation
; pointer, so the stride predictor fetches each new line before CONS gets there.
; param: CACHE=1
; param: PREFETCH=1
; expect: halt
; expect: gc == 0
; expect: r1_cells == 150
; expect: l1_miss <= 30
; expect: pf_used >= 60
; expect: cycles <= 5500
    li   r13, 0
    li   r8, 150
    li   r9, 0
    li   r10, 0
build:
    beq  r8, r13, built
    cons r1, r8, r1         ; every round
    bne  r9, r13, skip2
    cons r2, r8, r2         ; one round in three
skip2:
    bne  r10, r13, skip3
    cons r3, r8, r3         ; one round in five
skip3:
    cons r4, r8, r4         ; every round
    addi r9, r9, 1
    li   r6, 3
    bne  r9, r6, pok
    li   r9, 0
pok:
    addi r10, r10, 1
    li   r6, 5
    bne  r10, r6, qok
    li   r10, 0
qok:
    addi r8, r8, -1
    jmp  build
built:
    halt
