; A timer interrupt happens once. If the kernel returns without setting the
; timer again, the program runs on undisturbed.
; expect: halt
; expect: r1 fixnum 50
; expect: r2 fixnum 98        one timer interrupt, then the program's svc
; expect: kentries == 2
    jmp  boot                  ; 0: reset
    jmp  vector                ; 1: the normal world enters the secure world here

boot:
    li   r1, user
    mts  seclimit, r1
    lcode r1, user
    mts  epc, r1
    li   r1, 7
    mts  timer, r1
    li   r8, 0
    li   r7, 10
    eret
vector:
    mfs  r1, cause
    mul  r8, r8, r7
    add  r8, r8, r1
    li   r2, 8
    beq  r1, r2, finish
    eret                       ; timer: just go back
finish:
    getu r1, r1
    mov  r2, r8
    halt
user:
    li   r1, 0
    li   r2, 50
loop:
    addi r1, r1, 1
    blt  r1, r2, loop
    svc
