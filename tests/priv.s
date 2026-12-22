; Every secure-world instruction faults in the normal world, with its own
; cause, and has no effect there.
; expect: halt
; expect: r1 fixnum 8         eight instructions tried, eight faults
; expect: r2 fixnum 70        the kernel's registers and specials are untouched
; expect: outs == 0
    jmp  boot                  ; 0: reset
    jmp  vector                ; 1: the normal world enters the secure world here

boot:
    li   r1, user
    mts  seclimit, r1
    lcode r1, try8
    scons r10, r1, r0
    lcode r1, try7
    scons r10, r1, r10
    lcode r1, try6
    scons r10, r1, r10
    lcode r1, try5
    scons r10, r1, r10
    lcode r1, try4
    scons r10, r1, r10
    lcode r1, try3
    scons r10, r1, r10
    lcode r1, try2
    scons r10, r1, r10
    lcode r1, try1
    scons r10, r1, r10
    li   r11, 0
    li   r5, 70
    mts  kstate, r5
next:
    btag r10, nil, finish
    car  r1, r10
    cdr  r10, r10
    mts  epc, r1
    eret
vector:
    mfs  r1, cause
    li   r2, 6
    bne  r1, r2, finish
    addi r11, r11, 1
    jmp  next
finish:
    mfs  r2, kstate
    mov  r1, r11
    halt
user:
try1:
    halt
    svc
try2:
    scons r1, r1, r1
    svc
try3:
    eret
    svc
try4:
    mfs  r1, kstate
    svc
try5:
    li   r1, 1
    mts  kstate, r1
    svc
try6:
    getu r1, r1
    svc
try7:
    setu r1, r1
    svc
try8:
    out  r1
    svc
