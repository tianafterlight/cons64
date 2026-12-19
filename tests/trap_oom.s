; A list that grows without bound must end in an out-of-memory trap.
; param: AW=6
; expect: trap oom
; expect: gc >= 1
    li   r2, 1
loop:
    cons r1, r2, r1
    jmp  loop
