; Two worlds, each with its own registers. The kernel starts a program in the
; normal world; the program computes, then asks for the kernel with SVC and
; is resumed with an answer. Neither side sees the other's registers.
; expect: halt
; expect: r1 fixnum 85        cause 8 (svc) + the kernel's own r3, still 77
; expect: r2 fixnum 47        what the program computed from the answer
; expect: kentries == 2
    jmp  boot                  ; 0: reset
    jmp  vector                ; 1: the normal world enters the secure world here

boot:
    li   r1, user
    mts  seclimit, r1          ; code from here on belongs to the normal world
    lcode r1, user
    mts  epc, r1
    li   r3, 77                ; a kernel value in r3
    li   r9, 0                 ; entries so far
    eret
vector:
    addi r9, r9, 1
    li   r1, 1
    bne  r9, r1, second
    getu r2, r1                ; first call: the program's r1
    addi r2, r2, 30
    setu r1, r2                ; answer in the program's r1
    eret                       ; resume after its svc
second:
    mfs  r1, cause
    add  r1, r1, r3
    getu r2, r2
    halt
user:
    btag r3, nil, fresh        ; the program's r3 is its own: NIL, not 77
    li   r2, -1
    svc
fresh:
    li   r3, 5
    li   r1, 12
    svc                        ; -> 42
    add  r2, r1, r3            ; 42 + its own r3 = 47
    svc
