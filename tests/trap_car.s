; An integer cannot be dereferenced as if it were a pointer.
; expect: trap type
    li   r1, 64
    car  r2, r1
    halt
