; WAIT belongs to the secure world, like every special register: a program
; in the normal world cannot put the processor to sleep.
; expect: halt
; expect: r1 fixnum 6         a privilege fault
; expect: kentries == 1
    jmp  boot                  ; 0: reset
    jmp  vector                ; 1: the normal world enters the secure world here
boot:
    li   r1, user
    mts  seclimit, r1
    lcode r1, user
    mts  epc, r1
    eret
vector:
    mfs  r1, cause
    halt
user:
    mts  wait, r0
    svc
