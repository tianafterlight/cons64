; An all-zero instruction word is illegal.
; expect: trap illegal
    li   r1, 1
    .word 0
    halt
