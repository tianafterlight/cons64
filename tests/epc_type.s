; The address the normal world resumes at must be a code pointer, like every
; other jump target. The kernel cannot set it from a number.
; expect: trap type
    li   r1, 100
    mts  epc, r1
    halt
