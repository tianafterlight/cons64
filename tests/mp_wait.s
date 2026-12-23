; WAIT: a processor that writes the WAIT special register goes no further
; until another processor kicks it. Processor 0 sleeps while processor 1
; counts down, leaves a value in the shared KSTATE register and kicks.
; Sleeping executes nothing: the instruction count is processor 1's loop
; and little else.
; param: NCPU=2
; expect: halt
; expect: r1 fixnum 77        what processor 1 left before the kick
; expect: instrs <= 640
    lcode r2, second
    mts  boot, r2
    mts  wait, r0              ; sleeps here
    mfs  r1, kstate
    halt
second:
    li   r4, 300
    li   r5, 0
delay:
    addi r4, r4, -1
    bne  r4, r5, delay
    li   r1, 77
    mts  kstate, r1
    mts  kick, r0
stay:
    mts  wait, r0              ; nobody kicks this one
    jmp  stay
