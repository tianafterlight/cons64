; Recursive factorial. The call stack is a list of cons cells in sp.
; expect: halt
; expect: r1 fixnum 3628800
    li   r1, 10
    call fact
    halt

fact:                   ; r1 = n  ->  r1 = n!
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
