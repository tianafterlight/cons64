; A fault in the normal world does not stop the machine. It enters the
; kernel with the cause, and the kernel carries on.
; expect: halt
; expect: r1 fixnum 1435      type, jump, illegal, protection: in that order
    jmp  boot                  ; 0: reset
    jmp  vector                ; 1: the normal world enters the secure world here

boot:
    li   r1, user
    mts  seclimit, r1
    lcode r1, try4
    scons r10, r1, r0
    lcode r1, try3
    scons r10, r1, r10
    lcode r1, try2
    scons r10, r1, r10
    lcode r1, try1
    scons r10, r1, r10
    li   r11, 0
    li   r9, 10
next:
    btag r10, nil, finish
    car  r1, r10
    cdr  r10, r10
    mts  epc, r1
    eret
vector:
    mfs  r1, cause
    mul  r11, r11, r9
    add  r11, r11, r1
    jmp  next
finish:
    mov  r1, r11
    halt
user:
try1:
    add  r1, r0, r0            ; adding NIL
try2:
    jr   r0                    ; jumping through NIL
try3:
    .word 0                    ; no such instruction
try4:
    jmp  boot                  ; kernel code
