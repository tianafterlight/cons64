; A tag fault suppresses writes from the faulting and younger instructions.
; expect: trap type
; expect: r1 fixnum 7
; expect: r2 fixnum 9
; expect: instrs == 2
    li   r1, 7
    li   r2, 9
    add  r1, r1, nil
    li   r2, 99
    halt
