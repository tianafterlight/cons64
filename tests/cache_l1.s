; A 16-cell list is 4 lines and fits in L1 (8 lines): after the misses that
; first touch each line, 50 walks are all hits and cost what the ideal heap costs.
; param: CACHE=1
; param: PREFETCH=0
; expect: halt
; expect: r1 fixnum 6800
; expect: l1_acc >= 1600
; expect: l1_miss <= 4
; expect: cycles <= 7100
    li   r13, 0
    li   r2, 16
    mov  r4, nil
build:
    beq  r2, r13, built
    cons r4, r2, r4
    addi r2, r2, -1
    jmp  build
built:
    nop
    li   r12, 50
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
