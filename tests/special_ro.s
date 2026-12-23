; CAUSE and ULIVE are read only (so are CPU and NCPU), and there are no
; special registers past 11. Writing one of them is an illegal instruction.
; expect: trap illegal
; expect: r2 fixnum 0         reading CAUSE works, and it is 0 after reset
    li   r2, 55
    mfs  r2, cause
    li   r1, 3
    mts  cause, r1
    halt
