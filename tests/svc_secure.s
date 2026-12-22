; SVC is how the normal world asks for the secure world. In the secure world
; it is illegal.
; expect: trap illegal
    li   r1, 1
    svc
    halt
