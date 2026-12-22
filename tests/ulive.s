; The collector reports how many cells the normal world's registers reach.
; The program holds a list of 10 cells and some garbage, the kernel holds 7
; cells of its own, and the count is exactly 10.
; expect: halt
; expect: r1 fixnum 10
; expect: r2 fixnum 0         and before any collection it reads 0
; expect: gc == 1
    jmp  boot                  ; 0: reset
    jmp  vector                ; 1: the normal world enters the secure world here

boot:
    li   r1, user
    mts  seclimit, r1
    lcode r1, user
    mts  epc, r1
    li   r2, 7
kcells:
    scons r5, r2, r5           ; 7 secure cells, held by the kernel
    addi r2, r2, -1
    bntag r2, fixnum, kdone
    li   r3, 0
    bne  r2, r3, kcells
kdone:
    mfs  r9, ulive
    eret
vector:
    gc
    mfs  r1, ulive
    mov  r2, r9
    halt
user:
    li   r2, 10
    li   r3, 0
ucells:
    cons r5, r2, r5            ; a list of 10
    cons r6, r2, r2            ; and a cell nobody keeps
    addi r2, r2, -1
    bne  r2, r3, ucells
    mov  r6, r0
    svc
