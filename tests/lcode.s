; LCODE makes a code pointer that JR accepts.
; expect: halt
; expect: r1 fixnum 7
    lcode r5, target
    li   r1, 0
    jr   r5
    halt
target:
    li   r1, 7
    halt
