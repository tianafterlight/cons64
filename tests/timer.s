; The timer counts instructions the normal world completes, and interrupts
; it between two instructions. The kernel sees exactly how far it got.
; expect: halt
; expect: r1 fixnum 402       the counter was 2 after 5 instructions and 4 after 4 more
; expect: r2 fixnum 99        both entries were timer interrupts
; expect: kentries == 2
    jmp  boot                  ; 0: reset
    jmp  vector                ; 1: the normal world enters the secure world here

boot:
    li   r1, user
    mts  seclimit, r1
    lcode r1, user
    mts  epc, r1
    li   r1, 5
    mts  timer, r1
    li   r9, 0
    li   r8, 0
    li   r7, 10
    eret
vector:
    mfs  r1, cause
    mul  r8, r8, r7
    add  r8, r8, r1            ; causes, as digits
    addi r9, r9, 1
    li   r2, 2
    beq  r9, r2, finish
    getu r10, r1               ; the counter after li, addi, jmp, addi, jmp
    li   r1, 4
    mts  timer, r1
    eret                       ; resumes exactly where it was interrupted
finish:
    getu r1, r1                ; the counter after addi, jmp, addi, jmp
    li   r2, 100
    mul  r2, r2, r1
    add  r1, r2, r10
    mov  r2, r8
    halt
user:
    li   r1, 0
loop:
    addi r1, r1, 1
    jmp  loop
