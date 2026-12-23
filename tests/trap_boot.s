; BOOT takes a code address, and nothing else.
; expect: trap type
    li   r1, 5
    mts  boot, r1
    halt
