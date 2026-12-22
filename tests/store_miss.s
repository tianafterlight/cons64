; SETCAR and SETCDR on cells whose cache line is no longer in L1. The store
; has to wait for the line, and each instruction after it must run exactly
; once. r1 counts those instructions; r2 is the sum of the list over 5 walks.
; expect: halt
; expect: r1 fixnum 5505
; expect: r2 fixnum 20125
    li   r13, 0
    li   r2, 60
    li   r3, 20
    li   r11, 10
    mov  r4, nil
build:
    beq  r2, r13, built
    cons r4, r2, r4
    bne  r2, r3, not20
    mov  r5, r4             ; the cell holding 20
not20:
    bne  r2, r11, not10
    mov  r6, r4             ; the cell holding 10
not10:
    addi r2, r2, -1
    jmp  build
built:                      ; r4 = (1 2 ... 60)
    cdr  r9, r5             ; the rest of the list after 20
    li   r12, 5
    li   r1, 0
    li   r10, 0
round:
    beq  r12, r13, done
    setcar r4, r12          ; each walk below ends at the far end of the list,
    addi r1, r1, 1          ; so these three cells have left L1 again
    setcar r6, r1
    addi r1, r1, 100
    setcdr r5, r9
    addi r1, r1, 1000
    mov  r7, r4
walk:
    btag r7, nil, wdone
    car  r8, r7
    add  r10, r10, r8
    cdr  r7, r7
    jmp  walk
wdone:
    addi r12, r12, -1
    jmp  round
done:
    mov  r2, r10
    halt
