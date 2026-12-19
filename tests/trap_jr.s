; An integer cannot be used as a jump target.
; expect: trap jump
    li   r1, 3
    jr   r1
    halt
    halt
