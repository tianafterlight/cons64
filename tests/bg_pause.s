; What background collection is for. 600 cells stay alive while 6000 are
; created and dropped. Each collection has to move all 600, which takes the
; collector several thousand cycles, but the program is never kept waiting
; for more than a few dozen at a time.
; param: AW=13
; expect: halt
; expect: r1 fixnum 180300
; expect: gc_bg >= 3
; expect: p_full == 0
; expect: p_wall == 0     nor did the program ever use up its share of the heap
; expect: pause_max <= 100
    li   r3, 0
    li   r2, 600
    mov  r14, nil
build:
    beq  r2, r3, churn
    cons r14, r2, r14
    addi r2, r2, -1
    jmp  build
churn:
    li   r2, 6000
cloop:
    beq  r2, r3, sum
    cons r6, r2, nil
    addi r2, r2, -1
    jmp  cloop
sum:
    li   r1, 0
    mov  r7, r14
sloop:
    btag r7, nil, done
    car  r8, r7
    add  r1, r1, r8
    cdr  r7, r7
    jmp  sloop
done:
    halt
