; The normal world cannot run kernel code. A direct jump, a call and a jump
; through a code pointer all fault at the first kernel instruction, before
; it does anything.
; expect: halt
; expect: r1 fixnum 3         three ways in, three protection faults
; expect: r2 fixnum 0         the kernel routine never ran
    jmp  boot                  ; 0: reset
    jmp  vector                ; 1: the normal world enters the secure world here

boot:
    li   r1, user
    mts  seclimit, r1
    lcode r1, try3
    scons r10, r1, r0
    lcode r1, try2
    scons r10, r1, r10
    lcode r1, try1
    scons r10, r1, r10
    li   r11, 0
    li   r12, 0
next:
    btag r10, nil, finish
    car  r1, r10
    cdr  r10, r10
    mts  epc, r1
    eret
vector:
    mfs  r1, cause
    li   r2, 5
    bne  r1, r2, finish
    addi r11, r11, 1
    jmp  next
secret:                        ; a kernel routine
    addi r12, r12, 1
    li   r1, 1234
    ret
finish:
    mov  r1, r11
    mov  r2, r12
    halt
user:
try1:
    jmp  secret
try2:
    call secret
    svc
try3:
    lcode r1, secret
    jr   r1
