; Changing a list while the collector is moving it. A 100-cell list is
; reversed in place seven times, each time right after enough garbage to
; start a background collection, so SETCDR keeps landing on cells the
; collector is in the middle of. A lost or stale link would change the
; order. r1 is the sum of position times value over the final list, which
; is 171700 only for (100 99 ... 1).
; param: AW=10
; expect: halt
; expect: r1 fixnum 171700
; expect: gc_bg >= 3
    li   r3, 0
    li   r2, 100
    mov  r14, nil
build:
    beq  r2, r3, built
    cons r14, r2, r14
    addi r2, r2, -1
    jmp  build
built:
    li   r12, 7
round:
    beq  r12, r3, check
    li   r2, 96
cloop:
    beq  r2, r3, rev
    cons r6, r2, nil
    addi r2, r2, -1
    jmp  cloop
rev:
    mov  r7, r14
    mov  r8, nil
rloop:
    btag r7, nil, rdone
    cdr  r9, r7
    setcdr r7, r8
    mov  r8, r7
    mov  r7, r9
    jmp  rloop
rdone:
    mov  r14, r8
    addi r12, r12, -1
    jmp  round
check:
    li   r1, 0
    li   r10, 1
    mov  r7, r14
sloop:
    btag r7, nil, done
    car  r8, r7
    mul  r11, r10, r8
    add  r1, r1, r11
    addi r10, r10, 1
    cdr  r7, r7
    jmp  sloop
done:
    halt
