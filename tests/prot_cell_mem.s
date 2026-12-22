; prot_cell again with only the check at the memory (SEC_CHECK=2): the
; processor lets the request out, and the memory refuses it.
; param: SEC_CHECK=2
; expect: halt
; expect: r1 fixnum 4
; expect: r2 fixnum 33
    jmp  boot                  ; 0: reset
    jmp  vector                ; 1: the normal world enters the secure world here

boot:
    li   r1, user
    mts  seclimit, r1
    li   r1, 11
    li   r2, 22
    scons r12, r1, r2          ; the secret cell
    lcode r1, try_setcdr
    scons r10, r1, r0
    lcode r1, try_setcar
    scons r10, r1, r10
    lcode r1, try_cdr
    scons r10, r1, r10
    lcode r1, try_car
    scons r10, r1, r10         ; the attempts still to run
    li   r11, 0                ; protection faults seen
next:
    btag r10, nil, finish
    car  r1, r10
    cdr  r10, r10
    mts  epc, r1
    setu r1, r12               ; the program is given the pointer itself
    li   r2, 99
    setu r2, r2
    eret
vector:
    mfs  r1, cause
    li   r2, 5
    bne  r1, r2, finish        ; anything but a protection fault ends the test
    addi r11, r11, 1
    jmp  next
finish:
    car  r1, r12
    cdr  r2, r12
    add  r2, r1, r2
    mov  r1, r11
    halt
user:
try_car:
    bntag r1, scons, wrong     ; it may look at the tag,
    mov  r4, r1                ; copy the pointer,
    bne  r4, r1, wrong         ; and compare it,
    car  r3, r4                ; but not open it
wrong:
    svc
try_cdr:
    cdr  r3, r1
    svc
try_setcar:
    setcar r1, r2
    svc
try_setcdr:
    setcdr r1, r2
    svc
