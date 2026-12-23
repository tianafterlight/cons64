; Four processors allocate on one small heap. Each keeps a list of 24 cells
; and makes 500 cells of garbage, reading its list as it goes, so there are
; many collections and each one starts with four processors in the middle of
; something. At the end each adds up its list; nothing may have been lost
; or mixed up with another processor's.
; param: NCPU=4
; param: AW=10
; expect: halt
; expect: r1 fixnum 240       24 * (1 + 2 + 3 + 4)
; expect: r2 fixnum 4
; expect: gc >= 8
    li   r1, 0
    cons r2, r1, r0            ; finished
    cons r2, r1, r2            ; total
    cons r2, r0, r2            ; lock
    mts  kstate, r2
    lcode r3, work
    mts  boot, r3
work:
    mfs  r13, cpu
    addi r9, r13, 1            ; what this processor's list holds
    li   r2, 24
    li   r5, 0
    mov  r3, r0
build:
    cons r3, r9, r3
    addi r2, r2, -1
    bne  r2, r5, build
    li   r2, 250
churn:
    cons r4, r2, r0            ; garbage
    cons r4, r4, r3            ; garbage that points at the list
    car  r8, r3                ; and reads of the list, some through the
    cdr  r7, r3                ; read barrier
    cdr  r7, r7
    car  r8, r7
    bne  r8, r9, wrong
    addi r2, r2, -1
    bne  r2, r5, churn
    li   r6, 0
    mov  r7, r3
add:
    btag r7, nil, added
    car  r8, r7
    add  r6, r6, r8
    cdr  r7, r7
    jmp  add
added:
    mfs  r10, kstate
    cdr  r11, r10
    cdr  r12, r11
take:
    li   r4, 1
    xchg r4, r10
    bntag r4, nil, take
    car  r7, r11
    add  r7, r7, r6
    setcar r11, r7
    car  r7, r12
    addi r7, r7, 1
    setcar r12, r7
    setcar r10, r0
    bne  r13, r5, park
    mfs  r9, ncpu
wait:
    car  r2, r12
    bne  r2, r9, wait
    car  r1, r11
    halt
wrong:
    li   r1, -1
    halt
park:
    jmp  park
