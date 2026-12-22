; The same walk as prefetch_on with the predictor off: L1 misses once a line.
; param: CACHE=1
; param: PREFETCH=0
; expect: halt
; expect: r1 fixnum 401000
; expect: gc == 1
; expect: l1_miss >= 850
; expect: pf == 0
; expect: cycles >= 50000
    li   r13, 0
    li   r2, 400
    mov  r4, nil
build:
    beq  r2, r13, built
    cons r4, r2, r4
    addi r2, r2, -1
    jmp  build
built:
    gc
    li   r12, 5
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
