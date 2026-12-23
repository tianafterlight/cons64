; xchg_prot again with only the check at the memory (SEC_CHECK=2): the
; processor lets the read out, the memory refuses it, and the write that
; would have followed never happens.
; param: SEC_CHECK=2
; expect: halt
; expect: r1 fixnum 5         a protection fault
; expect: r2 fixnum 11        the cell is unchanged
; expect: kentries == 1
    jmp  boot                  ; 0: reset
    jmp  vector                ; 1: the normal world enters the secure world here
boot:
    li   r1, user
    mts  seclimit, r1
    lcode r1, user
    mts  epc, r1
    li   r1, 11
    scons r12, r1, r0          ; the secret cell
    setu r1, r12               ; the program is given the pointer itself
    eret
vector:
    mfs  r1, cause
    car  r2, r12
    halt
user:
    li   r2, 99
    xchg r2, r1
    svc
