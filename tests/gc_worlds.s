; The collector's roots are the registers of both worlds and the kernel's
; root pointer. The kernel keeps a secure list, the program keeps a normal
; one and makes garbage until the heap has been collected several times.
; Both lists survive, and after every collection the testbench checks that
; each moved cell is still marked secure or normal as its pointer says.
; param: AW=7
; expect: halt
; expect: r1 fixnum 6         the kernel's secure list, 1 + 2 + 3
; expect: r2 fixnum 60        the program's list, 10 + 20 + 30
; expect: gc >= 4
    jmp  boot                  ; 0: reset
    jmp  vector                ; 1: the normal world enters the secure world here

boot:
    li   r1, user
    mts  seclimit, r1
    lcode r1, user
    mts  epc, r1
    li   r1, 3
    scons r2, r1, r0
    li   r1, 2
    scons r2, r1, r2
    li   r1, 1
    scons r2, r1, r2
    mts  kstate, r2            ; (1 2 3), secure, held only by KSTATE
    mov  r2, r0
    eret
vector:
    mfs  r3, kstate
    li   r1, 0
sum1:
    btag r3, nil, done1
    car  r4, r3
    add  r1, r1, r4
    cdr  r3, r3
    jmp  sum1
done1:
    getu r3, r5                ; the program's list
    li   r2, 0
sum2:
    btag r3, nil, done2
    car  r4, r3
    add  r2, r2, r4
    cdr  r3, r3
    jmp  sum2
done2:
    halt
user:
    li   r1, 30
    cons r5, r1, r0
    li   r1, 20
    cons r5, r1, r5
    li   r1, 10
    cons r5, r1, r5            ; (10 20 30)
    li   r2, 200
    li   r3, 0
churn:
    cons r4, r3, r3            ; garbage
    addi r3, r3, 1
    blt  r3, r2, churn
    svc
