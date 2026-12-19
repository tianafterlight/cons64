; Call fact(5) twenty times with room for only 16 cells, so collections happen while
; return addresses and saved values are live on the cons-cell stack.
; param: AW=6
; expect: halt
; expect: r1 fixnum 2400
; expect: gc >= 3
    li   r5, 0          ; total
    li   r6, 20         ; iterations left
    li   r7, 0
outer:
    beq  r6, r7, fin
    li   r1, 5
    call fact
    add  r5, r5, r1
    addi r6, r6, -1
    jmp  outer
fin:
    mov  r1, r5
    halt

fact:
    li   r2, 1
    blt  r1, r2, base
    push lr
    push r1
    addi r1, r1, -1
    call fact
    pop  r2
    pop  lr
    mul  r1, r1, r2
    ret
base:
    li   r1, 1
    ret
