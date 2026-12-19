; Adding a pointer to a number must trap, not produce a new pointer.
; expect: trap type
    li   r1, 1
    cons r2, r1, nil
    add  r3, r1, r2
    halt
