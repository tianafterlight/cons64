; A 100-cell list is 25 lines: too big for L1 (8 lines), small enough for L2
; (32 lines). Every walk misses L1 on each line and finds it in L2.
; param: CACHE=1
; param: PREFETCH=0
; expect: halt
; expect: r1 fixnum 50500
; expect: l1_miss >= 250
; expect: l2_miss <= 25
; expect: l3_miss <= 25
    li   r13, 0
    li   r2, 100
    mov  r4, nil
build:
    beq  r2, r13, built
    cons r4, r2, r4
    addi r2, r2, -1
    jmp  build
built:
    nop
    li   r12, 10
    li   r1, 0
rep:
    beq  r12, r13, done
    mov  r7, r4
walk:
    btag r7, nil, wdone
    car  r5, r7
    add  r1, r1, r5
    cdr  r7, r7
    jmp  walk
wdone:
    addi r12, r12, -1
    jmp  rep
done:
    halt
