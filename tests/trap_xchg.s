; XCHG needs a cell. Unlike CAR, it does not accept NIL: there is nothing
; to write into.
; expect: trap type
    li   r1, 7
    xchg r1, r0
    halt
