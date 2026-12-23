; So does a fault in the secure world on any processor.
; param: NCPU=2
; expect: trap type
    lcode r2, other
    mts  boot, r2
loop:
    jmp  loop
other:
    li   r3, 5
    add  r3, r3, r0            ; a number plus NIL
    halt
