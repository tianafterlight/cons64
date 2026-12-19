; Build the list (1 2 ... 100) and sum it by walking car/cdr.
; expect: halt
; expect: r1 fixnum 5050
; expect: gc == 0
    li   r2, 100
    li   r3, 0
    mov  r4, nil
build:
    beq  r2, r3, sum
    cons r4, r2, r4
    addi r2, r2, -1
    jmp  build
sum:
    li   r1, 0
sloop:
    btag r4, nil, done
    car  r5, r4
    add  r1, r1, r5
    cdr  r4, r4
    jmp  sloop
done:
    halt
